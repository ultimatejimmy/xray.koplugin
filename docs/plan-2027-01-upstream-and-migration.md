# Plan for January 2027: today's readers, and giving the work back

*Analysis of 31 December 2026, nothing is built. It completes [plan-2027-01-data-and-tree.md](plan-2027-01-data-and-tree.md) (the new store) with two questions: how do readers of the original plugin come over, and how can this work be merged into [the original](https://github.com/ultimatejimmy/xray.koplugin)?*

> **Decided by the reader on 31 December: this version goes its own way.** The data model has to be ours, and clean, and the author of the original will probably not want it. Of the paths of section 4, the third is taken. The add-on and the large requests (8 to 10) are dropped. Small fixes may still be offered to him, when it costs nothing.

## 1. Who comes from where

| Reader | What is on the device |
|---|---|
| **Original plugin** (26.12.21 and before) | `xray_cache.lua` beside each book, sometimes `xray_cache.json`, and `settings/xray/series/<slug>.lua`. Versions 6.0 (since October 2026) and 6.1. **No `.graph.lua`, no `.ged`, no relationships** |
| **This version** | The same, plus permanent records, the graph, corrections, facts |

So the original has less to bring over, and simpler: people, places, terms, historical figures, the timeline, pictures, merges and deletions. Relationships start empty.

## 2. Bringing a book over

On the device, by itself, when the book is opened. No computer, no server, no AI.

```mermaid
flowchart TD
    A[Book opened] --> B{Already in the new store?}
    B -->|yes| Z[Read]
    B -->|no| C{Old files found?}
    C -->|no| Z
    C -->|yes| D[Read them, write one transaction]
    D --> E{Same numbers, name by name?}
    E -->|no| F[Undo. Go on with the old files, say so, keep a report]
    E -->|yes| G[One line of notice. The old files stay]
    G --> Z
```

1. **Old files are read, never changed.** Going back to the original plugin finds the book as it was on the day of the change.
2. **All or nothing.** A break, a full disk or a flat battery leaves the old state.
3. **The series follows the book.** Earlier volumes are read from their own old files, not from the copies in the current one. A volume whose file is gone comes from the series file.
4. **Entries without a position** (nearly half in books scanned by older versions) are searched in the text, in the background. Until found, an entry in a book being read is shown only if the old plugin showed it at this page: nobody loses anything overnight.
5. **Said in one line,** such as "85 people, 40 places and 120 terms brought over", with a report in Maintenance.

**Time:** the four real volumes, 11,700 rows, take 0.1 s on a computer once read. A few seconds for one book on a tablet seems likely, and has to be measured on a slow reader too.

**A way back with the new data:** the original plugin reads `xray_cache.json`, a format it has published ([EXTERNAL_DATA_FORMAT.md](EXTERNAL_DATA_FORMAT.md)). "Export for the original plugin" writes that file. Cheap to make, and it takes away the fear of trying.

An external tool is not needed. The same code can run in KOReader on a computer if a book ever fails.

### Tests

- Books made with the original plugin, in 6.0 and 6.1: a novel in progress, a finished one, a series, a collection of stories, a non-fiction book, one with `xray_cache.json`. **None is at hand today:** they have to be made with the original version, or given by its readers.
- A damaged file, a full disk, a stop in the middle.
- Every sheet before and after, at three pages.

## 3. What the reader chooses

| Switch | For a new reader | Coming from the original | Effect when off |
|---|---|---|---|
| **Relationships between people** | on | **asked once**, with what it costs | The scan does not ask for them: a shorter answer. No tree, no "Relationships" button |
| **X-Ray Companion** | off | off | Nothing is sent, nothing is shown but the switch |

The Companion switch exists since 31 December, on by default here because it was already set up. The first one is **new work**: today relationships are always asked for.

The new store is **not** a choice. Two ways of storing would mean doing and testing everything twice, for ever.

The Companion stays a repository of its own. The plugin only knows an address, a token, and the form of what it sends.

## 4. Giving the work back

### Where things stand

| | |
|---|---|
| Behind the original | **Nothing.** Its last version, 26.12.21-beta2, is already in this branch |
| Ahead of it | 89 program files, about 39,000 lines added; 55 of these files are new. With languages and tests, 224 files |
| Of these, relationships and companion | about 12,000 lines |
| Open requests | #193 (draft, the whole idea) and #191 (updater on Android). No answer yet |

**In one piece this cannot be merged.** Nobody can read 39,000 lines, and the author would have to maintain them. The history of the project says the same: short fixes are merged, while a request of 3,100 lines was declined politely, and the author then made a lighter version of the idea himself.

### What he can take

Small requests, each made from **his** latest version, each useful by itself, in his style (`.agents/rules`), with tests. The order goes from the easiest to accept to the hardest:

| # | Request | Why he would want it |
|---|---|---|
| 1 | Crash when KOReader's bottom menu is opened twice | A crash, in one small file |
| 2 | A chapter that always fails is asked for again without end; a chapter scanned already is paid for again after a change of layout | His readers pay for it |
| 3 | An answer already paid for is kept when the book is closed | The same |
| 4 | Tests that run on Windows | Helps whoever contributes |
| 5 | **The shorter list for the AI** | A quarter less text for each chapter, tried on three chapters |
| 6 | Categories, "one term, one meaning", words joined by a hyphen, words the reader adds or refuses | Better sheets, without relationships |
| 7 | A loss of data is noticed, and an earlier version put back | Trust |
| 8 | **The new store and the way over** | Fast saves, no copies. Only if he agrees with the model beforehand |
| 9 | Relationships, off by default | A new feature, with its switch |
| 10 | The link to the companion, off by default | Small, once 9 is there |

1 to 7 do not depend on January's work, nor on his answer about #193. Each has to be checked against his code first: he may have mended some of it himself. The gain in quality of 5 and 6 must be **shown** to him, with the same chapters scanned by both versions.

### If he proposes a user patch

*The reader expects this answer. It is what he proposed for the declined request of 3,100 lines, and he keeps [a page of such patches](https://github.com/ultimatejimmy/xray.koplugin/wiki/11.-User-Patches).*

A patch is one Lua file that KOReader runs at its start, and that replaces functions of the plugin from outside. It suits one added screen. It does not suit this work:

| | |
|---|---|
| **It does not run everywhere** | The F-Droid version of KOReader never runs user patches. Seen on 30 December on the reader's own tablet, where a fix made that way had no effect |
| It hangs on his private functions | Any new version of his can break it without a word |
| It is one file | Here there are 55 new files, and changes in 52 of his |
| It cannot change how data is stored | His code would go on writing the old files |

**A better answer to offer him: an add-on plugin.** `xray-companion.koplugin`, installed beside his. KOReader runs plugins in every version, one plugin can speak to another, and his own Storefront is a way to install plugins. He merges only **a few openings**, which are useful to anybody:

| Opening | What the add-on does with it |
|---|---|
| "A chapter was scanned" | Keep the facts, compute the tree |
| "What to add to the question and read in the answer" | Ask for the relationships, in the same request |
| "Buttons for this sheet", "lines for this menu" | Relationships, map, companion |
| "The reader is at this position" | Follow the page on the website |
| "The entries of this book, in a stable form" | Read his sheets without touching his files |

That is a request of perhaps two hundred lines: easy to read, and it obliges him to nothing. His readers get the rest only if they install the add-on, which is the switch asked for.

**Its price:** his files stay the master for people, places and terms. The new store would belong to the add-on, hold relationships, groups and proofs, and take in his sheets from one side only. Saves stay as slow as his are, and the old copies of earlier volumes remain. The improvements of the scan itself (requests 1 to 7) still have to go through him.

### Three paths, decided by his answer

| His answer | What we do |
|---|---|
| **Interested in the whole** | Agree on the model (8) before writing it, then go on in the order above |
| **"Make it a patch"**, or "not in my plugin" | Offer the openings and the add-on. He keeps his plugin, we keep our pace |
| **No answer** | This version goes on under its own name, with the way over of section 2 |

Requests 1 to 7 are offered in all three cases: they cost little and keep the versions close.

### Rules that keep all paths open

1. **Relationships and companion stay in files of their own, and speak to the rest through a few functions only.** They can then move into an add-on later.
2. New work goes into **new files**, and his files only get short calls. 52 of his files have been changed so far; that number should not grow.
3. The new store hands out sheets **in his form** (step 5 of the store). His later improvements then still fit.
4. His new versions are taken in **at once**, one by one.
5. A name of its own if the paths part: same folder, same settings and two updaters would harm readers. His updater must never replace this version, nor ours his.
6. His licence (MIT) asks to keep his notice. He is named as the author of the original.

## 5. Becoming a project of its own

### Before anybody else installs it

| | Today | To do |
|---|---|---|
| **Updates** | **Switched off on 31 December** (`OWN_RELEASES` in `xray_updater.lua`): nothing is looked for, and the buttons are hidden. The address in the file is still that of the original | Our own address with our first release, then switch it on. A plugin manager such as Storefront could still replace the plugin, as long as the name is the same |
| **Entering the key from a phone** | Goes through a server of the author (`xray-setup.ultimatejimmy.workers.dev`) | Our own, or only the direct way on the home network |
| **Name** | `X-Ray`, in the folder `xray.koplugin`, like his | A name and a folder of our own, so that nobody confuses them, and so that both can be installed |
| **Settings** | The same folder, `settings/xray` | A folder of our own. The old one is only read, by the way over of section 2 |
| **Help pages** | His wiki | Ours, or a link that says it is his |
| **Licence** | MIT, his name | His notice stays, ours is added. The first page says where this comes from, with thanks |
| **Donations** | His links | To be removed or left to him, but not passed off as ours |

With another folder for the plugin **and** for the settings, the way over becomes simpler and safer: his plugin and his files stay whole, and going back means switching ours off.

### What it frees

- The sheets in his form (step 5 of the store) are only a bridge. They can go once our screens have moved.
- His files can be rewritten, not only called.
- Old formats and unused code can go.

### What it costs

- **His work no longer comes by itself.** He has made most of this program, and publishes several times a month. Until release 1 his fixes are still taken in; after it, only those worth redoing by hand.
- The languages, the 20 AI services, the readers of every make: all of it is ours to keep working.
- **The code of today is not clean yet.** The many copies and formats that section 1 of the data plan complains of were for the most part added here, not by him. The plan is clean. It becomes true only if the old ways are really removed (step 11).

### Order

| When | What |
|---|---|
| First days of January | A short word to the author: thanks, and the choice made. Take in his last fixes |
| With release 1 | Books of the original for the tests; the way over; our own folders |
| Before a first public version | Name, key entry, help pages, licence |
| With release 2 | The switch for relationships |

## 6. To decide

1. **The name.**
2. **Relationships for those who come from the original:** asked once (proposed), or off until found in the menu?
3. **Who tests** with real books of the original plugin.
