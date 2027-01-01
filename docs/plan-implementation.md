# The new storage, step by step

*Written on 31 December 2026 with the reader. The reasons are in [plan-2027-01-data-and-tree.md](plan-2027-01-data-and-tree.md), the tables in [data-model.md](data-model.md).*

**Starting point:** this plugin, with the reader's own books. Bringing over the readers of the original plugin comes last.

## 1. The idea that makes it possible

91,800 lines of Lua, and 37 files that read the sheets directly. Rewriting them all at once would never end. But nearly everything about a **book** passes through two functions: `loadCache` and `saveCache` of `xray_cachemanager.lua`.

> **Those two functions change, the screens do not.** `loadCache` hands out sheets in today's form, made from the store. `saveCache` compares what it receives with what it handed out, and writes only the differences, as new rows.

Screens then move to the new model one at a time, or never. The present tests go on describing what must not change.

**Its limit:** as long as a screen uses today's sheets, today's code decides what is hidden from the reader. The `View` takes over screen by screen.

## 2. One master for each kind of data, at every step

| | Today | After step 7 | After step 11 |
|---|---|---|---|
| People, places, terms, events | Book files, permanent record, copies | **Store** | Store |
| Links, families | Graph file | Graph file, as today | **Store** |
| What the website receives | `.ged`, `.xray.json` | The same, made from the store and the graph | The same, until step 13 |

The links stay where they are until the tree is computed. Moving them earlier would give them two masters.

## 3. The steps

**Where we are: steps 1 to 5, 7, 10 and 11 are done (31 December).** The library is the master. Step 6, writing both for a few days, was dropped by the reader: he is the only user, and prefers to test the real thing.

### A. Foundations. The plugin in use does not change

| | What | Files | Done when |
|---|---|---|---|
| **1** | SQLite measured on the tablet, inside KOReader | A trial entry in the maintenance menu, removed afterwards | The sheets of a volume are read in less than 1 s; a save takes less than 0.1 s |
| **2** | The store: tables, all-or-nothing writes, numbered rows, daily copy, model version | `xray_store.lua`, its test | Tests pass on the computer, with real SQLite. A cut in the middle of a write loses nothing |
| **3** | The view, and the **file of rules**: kinds, links, limits, families of ties ([why](knowledge-graph.md#4-what-to-take-from-knowledge-graphs)) | `xray_view.lua`, `model_rules.json`, their tests | The 13 questions of `reading_trial.py` and the cases of `trial.py` pass in Lua |

**Step 1, measured on the tablet**, with invented rows as numerous as four volumes:

| | Asked | With KOReader's fast mode (WAL) | Without it |
|---|---|---|---|
| Save of one row, the slowest of 20 | 100 ms | **0.1 ms** | 6.5 ms |
| Save of a whole scan, 120 rows | 100 ms | **1 ms** | 8.8 ms |
| Read the facts of one volume | 1,000 ms | **6 ms** | 11 ms |
| Read those of four volumes | | 11.5 ms | 15 ms |
| Today's file of one volume, for comparison | | 14.6 ms | |

The writing has been measured, not a power cut: in the fast mode the last seconds before one may be missing, but the file stays whole.

**Step 2:** `xray_store_schema.lua` (tables as data) and `xray_store.lua`. 26 tests, on real SQLite: a program killed in the middle of a write, a damaged file, a damaged copy, a file made by a newer version, a use from a child process.

**Step 3:** `model_rules.json`, `xray_model_rules.lua` and `xray_view.lua`. 20 tests: the 13 questions about the open book, the paper cases that concern the view, and a search for leaks over 1,600 random rows at 12 places. Breaking the view in six ways is noticed each time. The cases about uncles and in-laws wait for step 10.

### B. The reader's books, on copies

| | What | Files | Done when |
|---|---|---|---|
| **4** | Import of a whole series | `xray_store_import.lua` | The four volumes come in. Every field of today is placed, or named as dropped |
| **5** | Comparison, old and new, **at every chapter** | `tools/compare_store.lua` | No difference left unexplained, and no leak |

**Step 4, the four volumes brought over** (`xray_store_import.lua`, 11 tests with invented volumes). On copies, without any request to the AI:

| | |
|---|---|
| Time, on the computer | less than 1 s for the four volumes |
| Size | 4.4 MB, against 16 MB in `settings/xray` and 1 to 2 MB beside each book |
| Brought over | 1,243 entities, about 2,560 names, 9,900 facts, 200 events, 255 moments, 18 journeys |
| Fields without a place in the model | **none** |
| Copies of an earlier volume, not brought over | 74 |
| Texts no screen shows today, kept aside (`old_description`) | 571 |

**Checked by a second tool** that does not know the import: it looks for each of 19,555 old texts in the store. It found what the import had not said: paid texts left behind, names learnt by copies, volumes' own texts taken for copies. All corrected. About ten remain, all known: roles that a later state had replaced.

To know:

- **518 entries have no position**, nearly all in volumes 1 and 3, which are read. They are known from the end of their volume. In the volume being read there are 4.
- **Persons are joined between volumes** by the number of the family graph, else by an exact name. Never by a name that is only close.
- **The size is more than the 1.6 MB of this morning's estimate**: that one had fewer facts, no proof with each and shorter numbers.
- **Links between people are not in the store yet** (section 2).
- **Chapters keep the numbers of their volume's file.** Those of an older volume may be counted otherwise than by the plugin today. Harmless while that volume is wholly read; to be settled in step 6, by the titles.

**Step 5, old and new side by side** (`tools/compare_store.lua`): the plugin's own code and the view answer the same 143,355 questions, at three places of every chapter of the four volumes.

**It found four mistakes of the import, all of them corrected:**

| Mistake | Effect it would have had |
|---|---|
| "0 % of the chapter" was sometimes only a default. The page told the truth | About 23 states of volumes 3 and 4 shown too early |
| The summary of an old event without a place inside its chapter | Shown at the start of the chapter, not at its end |
| An entry whose name is met before anything is said of it | Shown empty |
| A text put aside by a rebuild | Back on the screen |

**What still differs, and why:**

| Difference | Reason | Which is right |
|---|---|---|
| Entries without a position, or of the older form | Today their name shows from the first page | The new one: late rather than early |
| Terms and people met in an earlier volume | Today their text of this volume, or their other names, show before their page | The new one. **Today this is a spoiler** |
| Details learnt in an earlier volume | Today missing from the sheet of the next volume | The new one |
| Details that wait for their chapter | They were still waiting in the file; the comparison does not turn the pages | Same result in use |
| Two entries joined | Each now shows what the other knew | The new one |
| Shown a little later, in the same chapter (about 60 cases) | Place not precise enough: end of the chapter | Today's, by a few pages. Accepted |
| Seven terms at the first page of a chapter of one page, two events without a chapter number | The invented layout of the comparison | None |

**Leaks** (`tools/leak_check.lua`): the old files are read again without the import, to know the first place of each text. Of 556,812 texts handed out by the view, chapter after chapter, 91,862 can be checked that way. **None comes from a later chapter.** Moving the reader back by one chapter makes the same check fail, as it should.

Both tools print numbers only, never a text. They compare chapters and places, not what screens do with them: that is step 6.

### C. The switch

| | What | Done when |
|---|---|---|
| ~~6~~ | ~~In the shadow: both written, the old one read~~ | Dropped. Random trials took its place, see below |
| **7** | **The store becomes the master.** Old files stay where they are and are no longer written. The copies of earlier volumes are no longer made | All tests pass. The tablet opens a book as fast as before |

**Step 7, how it works**

| File of the plugin | Job |
|---|---|
| `xray_library.lua` | Load a book, save what changed, a whole series. The only door |
| `xray_store_export.lua` | Makes entries in today's form from the rows, for the screens |
| `xray_store_draft.lua` | Compares, and writes only the differences |
| `xray_cachemanager.lua`, `xray_volume_store.lua`, `xray_seriesmanager.lua` | Keep their functions, and ask the library. Without SQLite they still use the old files |

- **The first opening of a book brings its whole series over.** Old files are read, never changed.
- **One write for a burst of saves**, 1.5 s after the last. At once when the book closes or the device sleeps.
- **The file is opened for each piece of work and closed again**: the plugin starts other processes, and an open SQLite file must not be shared with them.
- **A copy a day** of the library (`.day`, `.day2`), and the text record of each book, also once a day, for "Restore an earlier version".
- If the library cannot be opened, the old files are shown and nothing is written.

**What was checked instead of days of use:**

| Check | Result |
|---|---|
| 3,600 changes at random (texts, merges, deletions, undoing, new chapters, closing and opening), each read again from the file | No difference. It found eight mistakes on the way, all corrected |
| Today's screens fed by the old files and by the library, at three places of every chapter | The same, but for the known differences of step 5 |
| What the website receives, made both ways at chapter 16 | The same 235 people, the same 4 books and friezes. More places, see below |
| All the tests of the plugin, without and with the library (`XRAY_LIBRARY=1 sh tools/run_all.sh`) | 1,880 pass both ways |

**On the tablet, 31 December, 14:39:** four volumes brought over in one to two seconds, the same 15,414 rows as on the computer, file 7 MB. The first save took 0.24 s. The website had its package 16 s after KOReader started: 235 people, 4 books, 100 chapters, as before. No error.

**A mistake of today found on the way:** the map took the places of earlier volumes for places of the open book, and hid those of chapters beyond the present one. On the website: 212 places, 208 before (the copies of earlier volumes covered for most of them).

### What is not in the library yet

| File | Why, and when it goes |
|---|---|
| `series/<slug>.graph.lua` | **Now only a picture** of the tree, quicker to read. Made again from the rows when it is missing, damaged or older. `.mine` and `.prev` are no longer written |
| `series/<slug>.facts.lua`, `.corrections.lua` | Verified facts and the log of corrections, put on top of the tree each time it is read: step 14 |
| `series/<slug>.ged`, `.xray.json`, `.zip` | What is sent to the website: step 13 |
| `xray_cache.prior-*.lua` beside the book | Copies of earlier volumes for today's screens. Can be made again at any time. Gone when the screens read the view: step 14 |
| `.stamp`, `.content` beside the book | A few bytes, to know that something changed: step 14 |
| `xray_entity_cache.cache`, `xray_unit_cache*.cache` | **They stay files.** Places of underlined words and units in the present layout: made again by themselves, and of no use elsewhere |
| `settings.json`, answers of the AI not read yet | They stay files: settings and passing things |
| `xray_cache.lua`, `books/`, `series/<slug>.lua` | **No longer used.** Left as they were on the day of the change, as a way back. To be removed by hand later |

### D. What the reader will see

| | What |
|---|---|
| **8** | **Collections of stories.** Each story with its own people, position and events. Somebody met in several stories is shared. **Moved before the tree**, at the reader's wish: it needs the store only |
| **9** | **The answer of the AI, completed.** A small addition, see section 4. Tried on two known chapters |
| **10** (done) | **Kinship worked out** from parents and unions, compared with today's tree. Degrees as paths, so that any language finds its word. Tried in French and in two languages that tell uncles apart |
| **11** (done) | **The links move to the store**, and the tree is made from them. A wrong merge can be undone. The word for both |
| **12** | **Groups**, on the sheets and on the graph |

**Steps 10 and 11, the tree** (`xray_tree.lua`, `xray_unmerge.lua`, 9 tests):

- **A link is a row**: `parent`, `union`, `kin` (brothers and sisters without a known parent), `tie`, and `word` (a word for two people that no link says). Families are not stored: they are the children of the same parents. Two parents make a couple only when a union says so.
- **Labels made from the links are never stored.**
- **The tree is made again in 0.01 s from the rows**, 0.7 s with all the people of four volumes. Before: 11 to 15 s on the tablet, fed on top of the old one.
- **What only the graph knew went into the sheets**: 74 occupations, birth dates, traits, names. A death without a place of its own is told at the end of what was read, not when somebody arrives.
- **A merge can be undone**: Maintenance, Merged entries. Each one gets back its texts, its names and its own links; what was learnt since stays with the one that was kept.

| Compared with the present graph, at chapter 16 | |
|---|---|
| People seen | 235 and 235 |
| Couples, parents, ties | all of them |
| Families | 44 for 45: one father stood in two |
| Descriptions, roles | About forty differ: the old graph kept the longest text it had ever seen |

**An error of the first import, repaired at the first opening:** two sheets of volume 1 carried an old number that now stands for somebody else, and had gone to that person.

**Not done yet:** the three words of a link are asked from the AI in step 9. Uncles and in-laws are still named by `xray_kin_terms.lua`, with its tables for some languages: paths for any language come with step 9 too.

**Memory and openings, on the tablet, 31 December, 15:45:** KOReader at rest after opening volume 4: **194 MB** (187 to 200 in the morning, before the library; 254 with its first version). What it took:

- What is needed to save by differences is kept for the open book only, and a volume in use is not read twice.
- **A circle of the older code was broken.** At each opening the clean-up of doubles took a daughter for her mother, as her name begins the same way; the tree put her back; both saved, and each save started the word search (39 s, twice), the tree and the website again.
- A save without anything new, or with only the page read, wakes nobody.

Each opening still reads the three earlier volumes to prepare what the website needs. That goes with step 13.

### E. Afterwards

| | What |
|---|---|
| **13** | The website on the same model: [plan-website.md](plan-website.md) |
| **14** | Old code and old formats removed, and the lists made for some languages only. **Without this step nothing has become cleaner** |
| **15** | Readers of the original plugin; text packages; `.ged` |

**Next: 8, 9, 12, 13.** Work can stop after 7, 8, 11 or 13 and leave a plugin that is whole.

### Cleaning done (step 14)

| | |
|---|---|
| The package for the website, the numbered list of edits | Removed on 1 January 2027. Rows took their place |
| Functions nothing calls, "Rebuild cache from graph" | Removed on 31 December |
| A second copy of the reader's corrections, in the notes of the tree | Removed: the library alone holds them |
| Daily copies as text of each volume | No longer written: the library keeps its own |
| **The old form of the entries, which the screens still read** | **To do**, one screen at a time: the library translates its rows for them (`xray_store_export.lua`), and back (`xray_store_import.lua`) |

Memory, KOReader closed and opened again the same way: 217 MB without the plugin; with it 248 on 31 December, 234 on 1 January.

### Words of a language left in the code (step 14)

| Where | What | Instead |
|---|---|---|
| Namesakes (`findPersonForCharacter`) | Done on 31 December: "son of", and a name of a book | The entity of the sheet, then birth, sex, other names |
| Family links judged by sentences in French and English (`harvestCacheKinship` and what it used) | Done on 31 December: 437 lines, most of them called by nothing | Two people each the parent of the other: the younger one is the child |
| `split_role_pair`, `roles_same`, the names of kinship around `RelationLabels` in `xray_series_graph.lua` | Words of a link compared or joined with "et", "and" | The codes of the links |
| `GENERIC_NAME_TOKENS`, `PERSON_HONORIFICS`, `PERSON_TITLES`, `PERSON_STOP_WORDS`, `NAME_PARTICLES`, `ARTICLES` | Titles and small words, to tell a title from a name when a word of the book is touched | **With step 9:** the AI says of each name it gives whether it is a name or a title, in the scans there are already. Tried and dropped on 1 January: "a word shared by many people is a title". On the 239 people of the reader it takes Philippe, Jean and Bourgogne for titles, and misses *connétable*, *dauphin* and *duc* |

## 4. Found while reading everything again

| Found | Consequence |
|---|---|
| **The rule against spoilers was wrong** when an earlier volume is opened again: 5 wrong answers out of 13 | Corrected in [data-model.md](data-model.md), section 5, and tried |
| Nothing said who holds the links between the store and the computed tree | Section 2 above |
| A merge was called a "decision" in one document and a link in the other. The kind of an entity was a column, while rows never change | A merge is a `same` link, the kind is a fact |
| An event holds moments and journeys, which had no place | An event may be part of another; "from" and "to" are roles |
| Book type, layout, state of the searches had no place | `HOUSEKEEPING`, never shown |
| **The AI already gives** the page of each new entry and of each change, and the words of both sides of a link, or one word for both | The new answer is smaller than feared. Missing: the word for both when the two sides differ, the nature of a union, who belongs to which group, two people revealed to be one, and the family of a tie (alliance, conflict, authority) |
| Today's positions already have the chapter and the share of it (`chapter_pct`) | They come over without computing anything |
| Important phrases (`quotes`) are plain text without a position | Looked up in the text of the book. Not found: known from the last position of the sheet |
| KOReader's `conn:exec` cuts its text at every ";", even inside a description | Values are always bound, never written into the SQL |
| Saves run in a process apart, and an open SQLite file must never be shared with one | **Only the main process touches the store.** A process apart leaves its result in a file, as it already does for AI answers |

## 5. Settled

1. **One file for all books**, `settings/xray/library.sqlite3`, with a daily copy. People shared by several books need it.
2. **A series comes over as a whole**, when one of its books is opened.
3. **Earlier volumes count as read**, as today.
4. **The columns for sync are there from the first day**, even if the sync comes in step 13. Adding them later would mean numbering old rows afterwards.
5. **No AI request** in steps 1 to 8, except the reader's own scans.
6. **The website does not change** before step 13.

## 6. Needs the reader

| | When |
|---|---|
| Restart KOReader and touch the trial entry | Step 1 |
| **A collection of short stories** on the tablet. None was found by its title | Step 8 |
| Agree to a few paid requests | Step 9 |

**Going back:** until step 7, nothing to do. After it, the older plugin finds its files as they were on the day of the switch. What was scanned since then would be missing there.
