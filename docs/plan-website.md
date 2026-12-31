# The website on the new model

*31 December 2026. Nothing is built. The website is `xray-companion`; its own notes are in `architecture-companion-app.md`. The model is the one of [data-model.md](data-model.md).*

## 1. Today, and until this is done

**Nothing changes for the website.** The tablet goes on sending the same package (`.ged` and `.xray.json`), now made from the library. Edits made on the website come back by the same numbered list. Checked on 31 December: the same people, books and friezes, and more places on the map.

| | Today |
|---|---|
| New chapter | About 1 MB: the whole tree and all the sheets |
| Page turned | A few bytes |
| Kept on the server | Two files per version, ten versions |
| Read by the page | Both files, each time the revision changes |
| Conflicts | One field at a time, by comparing two clocks |

## 2. What it becomes

| | New |
|---|---|
| The server keeps | **The same SQLite tables** as the tablet. Node 22 and later has SQLite built in, so no new program |
| The tablet sends | The rows added since last time. A new chapter: a few hundred short rows, some 50 KB |
| The page receives | The entries in reach, once, then what changed |
| An edit on the website | A row, like any other, with source `reader`. No separate waiting list |
| Spoilers | **The server filters before it sends.** Today the page does it |
| Conflicts | Two rows that replace the same one: seen without any clock, on both sides |

## 3. Order

| | What | Done when |
|---|---|---|
| **A** | **The links in the library first** (steps 10 and 11 of the plugin). Sending half of the data by rows and the other half by files would give two masters | The tree of the website and of the tablet are worked out from the same rows |
| **B** | The rules once, for both: `model_rules.json`, and a file of cases with the expected answers | The view in JavaScript gives the same answers as the one in Lua, on the same cases |
| **C** | The server stores rows, beside its present files. It fills itself from the next full package | Both ways of making a page give the same page, for every chapter |
| **D** | Sync by numbers: "I hold tablet 1240, site 85" | The trial of `sync_trial.py` passes on the two real programs: lost answers, breaks, old copies put back |
| **E** | The page reads the new form. Edits become rows | An edit made while the tablet is off arrives, once |
| **F** | The old addresses, files and `ged-patch.js` go. `.ged` becomes an export and an import | |

**One address says which form it speaks** (`DEVICE.version`), so that a tablet and a server of different ages refuse each other instead of mixing.

## 4. Rules

1. The website stays usable without the tablet, and the tablet without the website.
2. The server never decides who wins: the model does, the same on both sides.
3. Reading position travels alone: a few bytes, the last one counts.
4. Keys, tokens and settings are never rows.
5. Before C, a copy of `data/`. Going back means the older server on the older files.

## 5. To decide

1. **Chapters analysed ahead.** They would be on the server. Proposed: the server filters them, so they never reach the browser.
2. **The demonstration library** (`public/ged/`): convert it, or leave it as files?
