# The screens on the library

*1 January 2027. Every sheet and the small window ask the library. Section 4 says what was done of each step, and why the rest waits. The library is described in [data-model.md](data-model.md), the cleaning done so far in [plan-implementation.md](plan-implementation.md), step 14.*

## 1. Where the old entries still are

The library is the master, but the plugin still works on entries of the old form, kept in memory (`self.characters`, `book_data`). `xray_store_export.lua` makes them from the rows. `xray_store_import.lua` and `xray_store_draft.lua` turn them back into rows, and write what differs.

Counted in the code: 69 files touch them in some way. Some 2,500 reads, 440 writes, 80 calls that save.

| | Files that hold most of it |
|---|---|
| **Show** | `xray_ui`, `xray_bottom_popup`, `xray_entity_list`, `xray_horizon`, `xray_data` |
| **Change** | `xray_entity_edit`, `xray_entity_names`, `xray_duplicates`, `xray_timeline_edit`, `xray_corrections` |
| **Fill, from the AI** | `xray_fetch` (the largest: 700 places), `xray_series_scan`, `xray_graph_analyze`, `xray_anthology` |
| **Tree** | `xray_series_graph`, `xray_graph_ui`, `xray_tree` |

Three faults of 31 December came from the way there and back: an emptied field that returned, quotes written once more at each save, a correction that came back from a second copy.

## 2. What it becomes

Two doors, and nothing else touches the rows:

- **`xray_reader.lua`, to ask.** "Who is this, at this page?" Made on `xray_view.lua`, which already holds every rule against spoilers and is checked by 316 questions shared with the website.
- **`xray_writer.lua`, to act.** One function for each thing the reader or the AI does: set a field, rename, merge, delete, add what a chapter says. The same table as the website ([sync-both-ways.md](sync-both-ways.md), section 4), whose `model/edits.js` is the model to follow.

## 3. As fast, and no heavier

| Need | How |
|---|---|
| Turning a page | Never asks the library. Words to underline stay in memory, as today: names and ids only |
| A list | Names, kind, role. Not the long texts |
| A sheet | Its texts are read when it opens, and let go when it closes |
| The same question twice | The answers for the present place are kept until the chapter or the data changes |

**Each step is measured before and after:** time to open a book, a sheet and a list, and memory with the same restart (234 MB on 1 January, of which 217 without the plugin). A step that is slower or heavier is not kept.

## 4. Steps

Each one ends with a plugin that works, a commit, and a few days of use. Old entries stay in memory until the last screen has left them.

| | What | Size | Done when |
|---|---|---|---|
| **1** (done) | **The net.** A record of what every screen shows, at several places of the four volumes | Small | The same record after each step, or a difference that is explained |
| **2** (done) | **The two doors**, with the cases of the website | Medium | They answer as `xray_view` and `edits.js` do |
| **3** (done) | **The sheet of a character** and the small window under a touched word read from the door | Medium | Same record. The most used screen, so the best trial |
| **4** (sheets done) | **Lists, places and map, terms, timeline** | Medium | Same record |
| **5** (waits) | **Corrections, names, merges, deletions** write through the door | Large | An edit on the tablet makes the same rows as on the website |
| **6** (waits) | **Scans write rows.** With step 9 of the general plan, as both change the same code: link codes, name or title | Large | A chapter scanned again gives the same entries |
| **7** (waits) | **The tree at the place of the reader** (`Tree.at`), no more picture of all volumes | Medium | Same families, children and ties |
| **8** (in part) | **Remove** the old entries and what served them | Medium | No `self.characters` left |

Reading comes before writing: a screen that reads wrongly shows it at once and harms nothing.

### What steps 1 and 2 left

- `tools/screen_record.lua <library>`: today's screens against `xray_reader.lua`, for every entry at places of every chapter; `--record` and `--against` tell whether a change moved anything. One volume at a time (`--volume=n`), on copies, to run four at once.
- `View:about(id)` and `View:light(fields)` read the rows of one entity, or a few fields of all. On the library of the reader, on a PC: a sheet takes 6 ms and 0.14 MB, instead of 88 ms and 6 MB. 20,064 answers compared with those of the whole view: none differs.
- `xray_writer.lua` against `model/edits.js` of the website: 2,410 random edits, the same rows.

Where the door does not answer as the screen of today, for step 3:

| | |
|---|---|
| Somebody known from an earlier volume only | The door knows them; the screen asks the tree |
| Traits, job, birth said in an earlier volume | Given by the door, not by the sheet of the volume |
| Two entries joined | One text, the latest of both; the screen shows that of the entry that was kept |
| Somebody dead in a later chapter, with no status before | The screen says it already (a spoiler); the door does not |
| A figure of history with two sheets | The door gives what the story says first |
| Date of birth said twice | The door takes the best source (`fixed_fields`), the screen the one of the volume |

### What step 3 left

`xray_shown.lua` gives both screens the entry they show. Everything comes from the library, earlier volumes included, so a sheet no longer loads the tree to fill its gaps. This volume's phrases and names come first. What somebody is (person, man or woman) is known from the start of the volume.

- On the tablet the library answers in 22 to 39 ms. The sheet is then drawn in 50 to 190 ms, as before; once a session it takes some 750 ms, as before too, whatever the sheet.
- Still the old way: an entry whose change could not be written.
- An edit is written a moment after it is made: a sheet opened before that writes it first.

### What is left, and what it would bring

Measured on the library of the reader (239 people, 207 places, 756 terms), on a PC:

| In memory for the open book | |
|---|---|
| The old entries | 1.4 MB |
| The copy a save compares them with | 0.7 MB |
| The family tree of the series | 3.0 MB |

Taking the old entries out of everything would free some 2 MB of the 160 that KOReader uses, for the largest and riskiest change of all. So:

- **Lists and timeline (4)** read the entries in memory: a list would otherwise ask the library for each of its lines.
- **Corrections (5)** go through the translator. Undoing one, the rewriting of a text by the AI and the notes of the tree all rest on the entry. `xray_writer.lua` is ready and agrees with the website; its turn comes with a reset of its own.
- **Scans (6)** come with the AI answers of step 9 of the general plan, once the reader has scanned more chapters.
- **The tree (7)**: the website already makes it at the place of the reader, from the same rows (`treeAt`). Here the screens of the tree would have to be written again.
- **Removed (8)**: the versions of each book, the watch for lost entries, and their words in 20 languages. Instead, a copy of the library can be put back.

## 5. What goes at the end

| Goes whole | Lines |
|---|---|
| `xray_store_export`, `xray_store_draft` | 719 |
| `xray_volume_store`, `xray_volume_loss`, `xray_book_versions` | 1,049 |
| `xray_prior_copies`, `xray_graph_backup` | 356 |

2,124 lines, and parts of `xray_cachemanager`, `xray_seriesmanager`, `xray_data`, `xray_library` and `xray_tree`, not counted here. `xray_store_import` (927) stays as long as a book or a reader of the original plugin has old files to bring in.

"Restore an earlier version of this book" went on 1 January 2027, replaced by putting back a copy of the library, as the reader chose. `xray_volume_loss` and `xray_book_versions` went with it.

## 6. Risks

- **Scans (step 6)** are the largest and the least covered by real use. Not before the reader has scanned a few chapters with the present version.
- **Two ways at once** during the steps: a screen on the door and another on the old entries. After each edit, the old entry is made again from the rows, never the reverse.
- **Books not yet in the library** open through the import, as today.
