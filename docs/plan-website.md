# The website on the new model

*31 December 2026, reviewed the same day by the session that keeps the website. Done on 1 January 2027, step F included. The website is `xray-companion`; its own notes are in [architecture-companion-app.md](../../xray-companion/docs/architecture-companion-app.md). The model is the one of [data-model.md](data-model.md).*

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
| The server keeps | **The same SQLite tables** as the tablet. Node has SQLite built in (`node:sqlite`, no flag needed: checked in the container, Node 22.24.0), so no new program. The image is pinned to an exact version, as Node still calls it experimental. Journal mode `delete`: one file to copy |
| The tablet sends | The rows added since last time. A new chapter: a few hundred short rows, some 50 KB |
| The page receives | The entries in reach, once, then what changed |
| An edit on the website | A row, like any other, with source `reader`. No separate waiting list |
| Spoilers | **The server filters before it sends.** Today the page does it |
| Conflicts | Two rows that replace the same one: seen without any clock, on both sides |

## 3. Order

| | What | Done when |
|---|---|---|
| **A** (done, 31 December) | **The links in the library first** (steps 10 and 11 of the plugin). Sending half of the data by rows and the other half by files would give two masters | The tree of the website and of the tablet are worked out from the same rows |
| **B** | The rules once, for both: `model_rules.json`, and a file of cases with the expected answers | The view in JavaScript gives the same answers as the one in Lua, on the same cases |
| **C** | The server stores rows, beside its present files. **The tablet sends them, as a full copy beside the package; the server never makes any** | Both ways of making a page give the same page, for every chapter |
| **D** (done, 31 December) | Sync by numbers, in both directions: [sync-both-ways.md](sync-both-ways.md). Edits go on by the old list until E | The two real programs, on copies: lost answers, breaks, old copies put back |
| **E** (done, 31 December) | The page reads the new form. Edits become rows | An edit made while the tablet is off arrives, once |
| **F** (done, 1 January 2027) | The old addresses, files and `ged-patch.js` go. `.ged` becomes an export and an import | |

**One address says which form it speaks** (`DEVICE.version`), so that a tablet and a server of different ages refuse each other instead of mixing.

### Who does what

| | Plugin | Website |
|---|---|---|
| **B** | **Done:** [model-cases.json](model-cases.json), 316 questions with their answers, and [how to use it](model-cases.md) | The view and the tree in JavaScript, tried on that file. It keeps a copy of the file and of the rules, with a test that compares the copies when both folders are there |
| **C** | Goes on sending the full package, and adds a full copy of its rows | The tables of `xray_store_schema.lua`, filled with these rows |
| **D** | Sends rows by number, and takes those of the website | The address that receives and gives them |
| **E, F** | Draws its own tree at the place of the reader (`Tree.at`), not from one picture for all volumes. Stops making `.ged` and `.xray.json`. **Then only does it stop reading the earlier volumes for the website** | The page on the new form |

### Step C, 31 December

- First transfer from the tablet: 17,098 rows in 18 parts, 8 seconds, nothing refused.
- Compared by the website, 100 chapters: the same people, parents, couples, siblings, ties and places at the place reached.
- Found by that comparison: 12 sheets of earlier volumes with an entity of their own, where the graph showed one person. Their rows now go to that person whenever the tree is made (`Tree.joinSheets`).
- For step E: a chapter may have several events, and a part with the note `journey` is a journey.

### Step D, 31 December

- Deployed. The real tablet and the real site exchange rows in both directions: 17,884 rows, every table the same.
- Edits go on by the old list until E, as planned.
- Before E: compare every field shown, not only who is there.

### The tree of the tablet, 31 December

Not rewritten for now. Its one picture for all volumes already hides each link and each person until their place. It is wrong only for a link that changes later in the book, or two people revealed later to be one: the real library has none (11 links replaced, all at their own place; 26 joined people, all by mistake from the start), as nothing writes such changes yet. To be done with step 9, which will.

### Until then

Fixed in the plugin on 31 December: everything was sent again at each opening, as the plugin compared before the book was read. Now the earlier volumes are read, and a package is sent, only when a chapter is begun or something has changed.

## 4. Rules

1. The website stays usable without the tablet, and the tablet without the website.
2. The server never decides who wins: the model does, the same on both sides.
3. Reading position travels alone: a few bytes, the last one counts.
4. Keys, tokens and settings are never rows.
5. **The tree is made at a place**, from `view:links()` (`Tree.at` in `xray_tree.lua`). Not from `Tree.fill`, which makes one picture for all volumes: there, a link replaced at chapter 9 is gone at chapter 5 too.
6. **An exchange is never cut.** It holds every row the other side lacks, and is written whole or not at all. A new chapter is some 50 KB, the first full copy a few MB.
7. **Rows of the present state** (`book`, `story`, `chapter`, `series`, `kin_word`) have no number, so "the rows after 1240" would miss them. They are small: all of them go with each exchange, before the others. **Only the tablet writes them**, so there is nothing to settle. A second tablet would need a rule.
8. **Of `housekeeping`, only the key `person` leaves the tablet**, and only until F: it is the number of a person in the page's edits. The rest holds paths, stamps and what was put aside.
9. The page asks for a place. The server never goes above the one reached in that story, unless the tablet says "whole book". So `reading` is known to the server for each story.
10. Until E, a sync asked by the website, or an edit received, still makes the tablet send a package.
11. Before C, a copy of `data/`. Going back means the older server on the older files.

## 5. To decide

1. **Chapters analysed ahead. Decided by the reader on 31 December:** the server holds them, and does not send them to the browser before the reader is there. The tablet holds them too, as today: they appear when they are reached, without any network.
2. **"Earlier versions". Decided by the reader on 31 December, for step D:** they can be looked at, and no longer put back. With rows, putting an old file back does not last: the tablet sends the later rows again. An error is corrected by a new row, or by undoing the merge, on both sides at once. After a serious accident, a daily copy is put back on the tablet, and the website follows.
3. **The demonstration library** (`public/ged/`). Proposed by both sessions: files until F, then converted with the `.ged` import that F needs anyway.
