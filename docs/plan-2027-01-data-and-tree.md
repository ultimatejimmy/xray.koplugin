# Data, family tree and story collections: the analysis

> **Brought forward on 31 December: work starts now.** The steps to follow are in [plan-implementation.md](plan-implementation.md). Where the two differ, that one is right. This page keeps the reasons and the measures.

*Analysis of 31 December 2026, nothing is built. It gathers three subjects that depend on each other: how data is stored, how the family tree is made, and books of short stories.*

## 1. What is wrong today

| Finding | Measured on the tablet, one series of 4 volumes |
|---|---|
| The same text is written many times | One sentence about one person is in **12 files**: book caches, permanent records, the series file, the graph, `.ged`, `.xray.json`, and their copies |
| Too many files | 16 MB in `settings/xray`, plus 1 to 2 MB of analysis beside each book, for about 1 MB of text of its own per volume |
| Several masters | People live in the volume, in the graph and in the `.ged`. Each can win, depending on the path taken |
| Any change rewrites everything | One new term: two full saves of the book (0.8 MB each), then 11 to 15 seconds to rebuild the tree |
| Nothing can be looked up | To find one entry, whole files are read into memory |
| An entry does not say what it is | People, places and terms are told apart by the list they sit in |

The causes are the same as for problems 5 and 6 of [architecture-koreader-plugin.md](architecture-koreader-plugin.md): results are stored in place of facts, so they have to be copied, merged and repaired.

## 2. The rule for the new model

> **Each fact is written once, with where it comes from and from which point of the book it is known. Everything else is computed from facts, and can be thrown away.**

The family tree, the sheet at page 197, the list of a story and the `.ged` up to chapter 8 then become four questions asked to the same data.

### What is stored

The classes and tables are drawn in [data-model.md](data-model.md). Why this is already a knowledge graph, and what to take from that field: [knowledge-graph.md](knowledge-graph.md).

| Table | Holds | Replaces |
|---|---|---|
| `series`, `book`, `chapter`, `story` | The structure. A chapter is known by number and title, never by page alone | Parts of every file |
| `entity` | A permanent id, a **type** (person, place, term, group), and a **scope**: one story, one book, the series | Four lists, `story_id`, copies of earlier volumes |
| `name` | Each name or alias, and from where it is known | `aliases`, `alias_visible_from`, `name_history` |
| `fact` | Entity, field, value, source, position, passage that proves it | `states`, `history`, `rich_visible_from`, `facts.lua` |
| `link` | Links between people, and with groups. One table, five kinds: parent, union, kin said, tie, member. See section 5 | `chapter_relations`, families and associations of the graph |
| `event` | What happens, when, where, with whom | `timeline`, `chapter_narratives` |
| `decision` | What the reader decided and that is not a fact: delete, distinct, link refused, quiet word. A merge is a `same` link, a name is a `name` | `corrections.lua`, `.mine`, `entity_merges`, `deleted_entities` |
| `scan` | Chapter, date, model, version of the instructions | `chapters_fetched`, `duplicates_checked` |
| `replaces`, `device` | Which row takes the place of which; what each device holds. The rows themselves are the journal | `.content`, `.stamp`, `companion_publish.json`, `live_sync.json`, the website's waiting list, fingerprints |

**Who wins,** in one place and in this order: the reader, verified facts, an import, the latest AI answer. Nothing is overwritten: a new row says which one it replaces, so a decision can be undone. For what changes in the story (role, description), a later chapter comes before an earlier correction.

**Nothing is stored without a position, nothing is read without the reader's.** The rules against spoilers are in [data-model.md](data-model.md), section 5. **Positions** are "chapter, and how far into it". Pages and xpointers depend on the layout and the edition; they are kept as a shortcut only.

**Rebuildable data** (underlined words, converted units) goes to a second file that may be deleted at any time.

## 3. SQLite on the tablet

**Recommended.** KOReader ships with it and uses it for its own statistics, vocabulary and library: `statistics.sqlite3` and `bookinfo_cache.sqlite3` are on this tablet. No extra program is needed.

| Gain | Limit |
|---|---|
| Writes only what changed, all or nothing: no half-written book | A binary file: nobody can correct it by hand. Hence the text package of section 4 |
| Indexes: the entries of a page or a name are read alone | Work moves from memory to disk. To be measured on the tablet before deciding |
| One file for all books, no copies of earlier volumes | One damaged file touches every book. Hence a daily copy, and one text package per book |
| The journal gives the changes since the last sync at once | Some devices cannot use its fastest mode (WAL). KOReader handles this per device, and the plugin must do the same |

It is no cure for memory: the plugin already uses little of it (section "Memory and battery" of the plugin document). The gain is in writing, in rebuilding and in having one truth.

## 4. Exchange format, companion and GEDCOM

### Three forms, one role each

| Form | Role | Made by |
|---|---|---|
| SQLite | The truth, on the tablet and on the server, with the same tables | Both |
| **Text package**, one per book (JSON, one entry per line, sorted, permanent ids) | Share, back up, correct by hand, follow in git | Both |
| `.ged` | **An extra, not a master** (decided on 31 December): export and import for Gramps and similar programs | Companion only |

**Why the package and not the `.ged` as the shared master.** GEDCOM is text and anybody can edit it, which was the aim. But it is made for families: terms, places, stories, proofs and "known from chapter 8" need private tags, and a genealogy program may drop those when it saves. The package keeps the aim (plain text, editable, comparable), and loses nothing.

The master is our own model, and the companion is its editor: it already edits people, links and places.

### What moves to the companion

- Making `.ged` files: the whole book, up to a chapter, or one per chapter. Each is a question asked to the facts.
- Reading a `.ged`: entries are matched by id, then by name; the differences are shown, and accepted one by one or together. An import never deletes what GEDCOM cannot hold.
- Preparing a book that has no data yet, from a `.ged` or a package, then sending it to the tablet.

**The plugin must stay complete without a server.** Many readers have no computer running. The tree and the sheets still work on the tablet, and a package can be read from a file. The conversion to and from `.ged` should run in the page itself, so that the public website offers it without a server.

### Sync

Rows are only added, each with the device that made it and its number there. Each side says which numbers it holds and receives what follows. A page turn sends the position only. Fields, conflicts and breakdowns: [data-model.md](data-model.md), section 6.

### A shared library, later

- **Copyright:** summaries written by the AI are one thing, passages of the book another. A package made for sharing leaves out quotes and proofs.
- **Private data:** reading position, choices about underlined words, keys and tokens never leave.
- **Editions and languages:** one book has many editions. Chapters are matched by number and title. A translation has other names, so a package states its language.
- **Trust:** what comes from others has its own source and never wins over the reader's own corrections.

## 5. Links between people

*Asked by the reader on 31 December: keep GEDCOM's way (few links written, the others worked out), or write every link?*

**Work them out, but do not copy GEDCOM's families.**

### Why work them out: measured on this series

| | Written as facts | Written link by link |
|---|---|---|
| Rows for 235 people | 63 children and the marriages | more than 1,000 more: 750 between blood relatives, 316 by marriage |
| A wrong father corrected | 1 row | every uncle, cousin and grandparent that followed from him |
| Spoilers | each fact has its position | each derived link needs the latest position of all its steps |

Finding every relative of **all 235 people** takes 1 ms on a computer without JIT, so about 15 ms on the tablet, which is some 15 times slower. Choosing the word for each link comes on top, and is already done today when the page opens. **The processor is no reason to store them.** The plugin already works this way (`xray_kin_terms.lua`).

### Why not GEDCOM's family

A GEDCOM family is a couple with its children. In this series 27 families of 45 lack one or both parents, because a novel often names only one. The family also ties two facts that a novel reveals apart: who the mother is, and who the father is. So each parent is a fact of its own, and a family is made only for a `.ged` export, by grouping the children of the same two parents.

### Five kinds of links

| Table | Says | Examples |
|---|---|---|
| `parent` | child, parent, **nature**: by birth, adoptive, foster, believed | Two rows for a child with two known parents, one when only the father is named |
| `union` | two people, **nature**: marriage, engagement, love affair; start, end and why | A widow, a marriage annulled |
| `kin_said` | the book states a degree, but not the steps behind it | "his uncle", "her cousin", "his brother" with no parent named |
| `tie` | anything but family: one word in each direction, start and end. Also between two groups | lord and vassal, rivals, two leagues at war |
| `member` | a person, or a smaller group, belongs to a group: role, start, end | a clan, a league, a school house, a crew, a guild |

Every row also has its source, its passage and the position from which it is known.

### Rules

1. **What can be worked out is never written.** Brothers and sisters follow from a shared parent.
2. **`kin_said` waits.** Once the facts prove the same degree, it is no longer shown, but stays as a proof. When they prove another, the reader is told: one of the two is wrong. Today 63 of 271 associations hold a family word ("Oncle" 14 times), mixed with offices and enmities in one text.
3. **Two clocks.** *Known from* chapter 12 is about the reader, *true from 1316 to 1322* is about the story. Both are needed to say "his wife", then "his widow".
4. **Two truths can live together.** A child believed to be one man's and revealed later to be another's has two `parent` rows, each with its nature and position. The first is not erased.
5. **A degree is a code, not a word** (`uncle`, `cousin.2`). The word is chosen when shown, **in the language of the book**, never in the language of the screens. Each link has three words: one side, the other side, and both ("brothers", "enemies"). See [data-model.md](data-model.md).
6. **Refused when written:** a third parent by birth, a person who is their own ancestor, a parent younger than the child.
7. **Relatives by marriage are worked out too,** through `union`. Only a marriage makes them: not an engagement, nor a love affair. After a death or an annulment the link is still shown, as a former one. The wife's father and the mother's new husband have two codes, although French says "beau-père" for both.
8. **One set of cases for both programs.** The rules exist twice, in Lua and in JavaScript. A shared file of small families with the expected words tests both.

All links of a series are a few hundred short rows: they are read once and kept in memory, and the way between two people is worked out there. SQLite only stores and finds them.

### Groups

*Added by the reader on 31 December: leagues, houses, clans and factions, to gather people in bubbles on the graph.*

A **group** is an entity like a person or a place: names, a sheet, a position from which it is known. Its kind is free (league, house, school, crew, order), so any book fits.

- **Several at once:** a person can belong to many groups, and a group can sit inside another. A bubble therefore cannot be the only way to see them.
- **It changes:** joining, leaving and being expelled have a start and an end. A traitor has two rows, "believed" and "real", each with its position, like a father revealed later.
- **Written once per person,** never as a link between all members: thirty members are thirty rows, not 435.
- **A dynasty is not worked out from births.** Who counts as one of the house is the book's decision. The tree may suggest members, and the reader or the text confirms.
- **On the graph:** one bubble per group, for the groups chosen by the reader, and a filter "only this group". Beyond four or five bubbles nothing can be read, so the largest groups of the chapter come first.
- **From the scan:** the same request as today would also return who joins, leads or leaves a group, with the passage. No request of its own.
- **From existing data:** terms sorted as "faction" become groups, without members. Members come from the links that name the group, the chapters scanned later, or the reader.

### To try on paper before any code

Half-brothers; a child whose father is revealed later; a marriage annulled and a second one; cousins who marry; an adopted heir; a godfather; two people of the same name in two stories; "his uncle" whose link becomes clear three volumes later; an ally who becomes an enemy; a spy in the opposite camp; a member of two leagues at war; a wrong merge undone.

## 6. Family tree and stories

- **The tree is computed** from these facts at a given position. A wrong merge is one `same` link: remove it, and the tree is right again.
- **Stories** are a scope. In a collection, people belong to one story by default; a place, book or creature shared by several stories belongs to the collection. A recurring person is one entity present in several stories.
- **Reading position by story:** not started, being read, read. Starting with the eighth story asks nothing about the first seven.
- **Namesakes** in the text are resolved by scope first: the entity of the story on the page wins.
- The website shows the story being read, with a choice for the others.

Today's story mode is a base to keep: it separates lists and AI requests, but the tree and the website know nothing of it, and the search for underlined names keeps one owner per name.

## 7. Bringing existing data over

**In detail, with the readers of the original plugin and how to give the work back: [plan-2027-01-upstream-and-migration.md](plan-2027-01-upstream-and-migration.md).**

Two kinds of readers must arrive safely, **without any AI request**:

| From | What is read |
|---|---|
| The original plugin (cache versions 6.0 and 6.1) | `xray_cache.lua` or `xray_cache.json` beside the book, and its series file |
| Files made by other programs | `xray_cache.json`, in the format published in [EXTERNAL_DATA_FORMAT.md](EXTERNAL_DATA_FORMAT.md): positions and entries marked `external`. The new text package takes its place, and this format must still be read |
| This version | Permanent records, graph, `.mine`, corrections, verified facts, chapter relations |

1. **Read only.** Old files are never changed or removed by the import. Going back means installing the older plugin.
2. **A book is brought over when it is opened**, and the whole library on request.
3. **Said and counted:** so many people, places, terms, links and corrections before and after. Any difference is shown by name, with the spoiler rules.
4. **Source kept:** `import`, with the original position when there is one. Without a position, the first chapter in which the name is found is used, and the entry says so.
5. **Never two masters:** once a book is over, only the new file is written.
6. Old files are offered for removal only later, by hand.

**Proof that it works:** for real books (copies), every sheet, list and tree is compared before and after at several pages. A difference is either explained or a mistake.

## 8. Review of the plan, 31 December

*Asked by the reader: are the model and the order of work right?* The direction is. The review found five things missing. They are now in the order of work below.

### Measured with the real data

The four volumes put into the planned tables, on a computer:

| | Today | In the new model |
|---|---|---|
| Size | 16 MB in `settings/xray`, plus the files beside the books | **1.6 MB** for the series: 1,201 entities, 2,462 names, 6,378 facts, 353 links, 325 events |
| Write one change | Two full copies of the book, 0.8 MB each, then the tree is rebuilt | 4 ms |
| All names visible at this page | Read with the whole file | 2 ms |
| One sheet, and its links | In memory | 0.2 ms |
| All links, for the tree | 11 to 15 s to rebuild | 0.5 ms to read |

The tablet is slower, its storage above all. The trial of step 1 remains necessary.

### What was missing

1. **What the AI has to answer.** The model has columns that no scan fills today: how far into the chapter, the three words of a link, membership of a group, the nature of a union, an identity revealed. Without a new form of answer they stay empty. It has to be tried on real chapters **before** the tables are fixed, with its cost: a longer answer costs more than a longer question.
2. **How the screens go on working.** 52 files read today's sheets directly, and 1,803 tests describe them. The `View` must first hand out sheets **in today's form**, made from the new store. Screens are then moved one at a time, or never.
3. **Data left out:** pictures, the author's page, the type of book, words tied to one entry at one place, state of the search for coordinates, names locked by the reader, summaries of the story so far.
4. **The website in the meantime.** Until the new sync exists, the tablet goes on making today's `.ged` and `.xray.json` from the new store. Nothing changes on the server before its turn.
5. **Two scans complete each other.** The rule "one scan counts" would lose good links. Corrected in [data-model.md](data-model.md), section 6.

Two warnings:

- **609 of 1,361 entries have no position,** nearly all in volumes read with older versions, and terms above all. Harmless for finished books. For somebody in the middle of a book, the import has to look for the name in the text.
- **The model does not make the AI better.** It keeps, corrects and joins what the AI finds. What the AI misses stays missed.

### Do problems 5 and 6 go away?

Asked by the reader on 31 December, about the two open problems of [architecture-koreader-plugin.md](architecture-koreader-plugin.md).

| | Solved by | What the past leaves behind |
|---|---|---|
| **5. The tree is fed, never computed** | Release 1 keeps the sources apart (AI, verified, reader). Release 2 computes the tree from them (step 6). From then on a mistake is one row | Of the 353 links of the series, only about 100 still exist as the AI gave them, chapter by chapter; none of volume 1. The others are in the tree alone. They come over as `import`, with their passage (270 of 271 associations and 35 of 45 families have one). A wrong one among them stays until it is corrected, and then for good. Of 28 recorded merges, 12 can be fully undone, as the original sheet was kept |
| **6. Too many copies** | Release 1, wholly: earlier volumes are read where they are | Nothing |

To do with step 4: look up every imported passage in the text of its book, without AI, and list the links whose passage is not found.

### What waits

These have their place in the model, and no code before somebody needs them: a third device, one person in two series, the shared library, `.ged`.

## 9. Order of work

Three releases. **Each one is usable by itself, and work can stop after any of them.**

### Release 1: one store. Fast saves, nothing copied

| Step | Result | Go on only if |
|---|---|---|
| 0 | The model tried on paper: **done on 31 December**. See [model-trial](model-trial/README.md) | |
| 1 | SQLite tried **on the tablet**, in KOReader, with the real data | A book opens in 3 seconds as today, a save takes less than 0.1 s, a sheet does not open more slowly |
| 2 | **The new answer of the AI**, tried on three known chapters | It fills the new columns, finds as much, and costs at most a quarter more |
| 3 | Copies of real books as test cases, one of them from the original plugin | |
| 4 | The store, and the import of old data, compared sheet by sheet | No difference left unexplained |
| 4b | A book of the original plugin is brought over when it is opened | Tried with books made by the original, 6.0 and 6.1 |
| 5 | The plugin works on the new store, through sheets in today's form. The website receives today's files | All present tests pass. Old files are no longer written |

### Release 2: the tree. What the reader will see

| Step | Result |
|---|---|
| 6 | The tree computed at the page read; a wrong merge undone; both words and the shared word of a link |
| 7 | Groups, on the sheets and on the graph |
| 8 | Collections of short stories |
| 9 | By touch: "What links them?", how a link has changed. See [knowledge-graph.md](knowledge-graph.md), section 7 |

### Release 3: the companion

| Step | Result |
|---|---|
| 10 | The same store on the server, sync by numbered rows |
| 11 | Text packages; removal of the old code and formats |
| Later | `.ged` in and out; shared library |

**Targets for the end of release 1:** less than 5 MB for a series of four volumes, no work after a page turn, KOReader at or under its present 190 MB.

## 10. To decide before starting

Decided on 31 December: no chat about the book, no local model, no link to Wikidata.

1. ~~The original plugin.~~ **Decided on 31 December: this version goes its own way.** Its readers can still bring their data over. See [plan-2027-01-upstream-and-migration.md](plan-2027-01-upstream-and-migration.md), section 5.
2. **Chapters analysed ahead.** With the journal, the server would hold them too. Today the tablet never sends them. Proposed: the server filters by position before sending anything to the page, so that nothing later than the reader ever reaches the browser.
3. **One file for all books, or one per series?** One file is recommended here; one per series is easier to copy and limits damage.
4. **The shared library:** where it lives and who accepts a contribution.
