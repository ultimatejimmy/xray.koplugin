# X-Ray plugin for KOReader: how the data flows

*Analysis of the code as installed on the tablet on 30 December 2026, updated the same day. What is fixed and what comes next is in section 7. The other half is in [architecture-companion-app.md](../../xray-companion/docs/architecture-companion-app.md).*

## 1. The short version

1. You read. The plugin watches the page number.
2. When you enter a chapter, it sends the **text of the next chapter** to the AI and gets back people, places, terms, one timeline event and relationships.
3. It adds that to the **book's cache**, and marks every new fact with the page where you may see it.
4. It adds the people and relationships of all volumes to one **family graph for the series**.
5. It sends the companion website a **snapshot**: the part of the graph you are allowed to see at your current page.
6. Corrections you make on the website come back as a **list of edits**, which the plugin applies to the graph.

```mermaid
flowchart LR
    Book[EPUB text] -->|chapter text| AI[(AI: Gemini)]
    AI -->|JSON answer| Merge[Merge]
    Merge --> Cache[Book cache<br/>xray_cache.lua]
    Cache --> Record[Permanent record<br/>books/Title.lua]
    Cache --> Series[Series file<br/>slug.lua]
    Series -->|earlier volumes| Cache
    Cache --> Graph[Family graph<br/>slug.graph.lua]
    Merge -->|relationships| Graph
    Facts[Verified facts<br/>slug.facts.lua] --> Cache
    Facts --> Graph
    Cache --> Screen[Sheets, underlines, timeline]
    Graph --> Screen
    Graph -->|snapshot| Web[(Companion server)]
    Web -->|edits| Graph
```

**Two things to remember**

- The **book cache** answers "what do I know about this book?". The **graph** answers "how are the people of the series linked?".
- Only the AI steps cost money. Everything else can be rebuilt on the tablet from the permanent records.

## 2. Which file holds what

`settings/` means `/storage/emulated/0/koreader/settings/xray/`. `sidecar/` is the `.sdr` folder next to each book. Sizes are yours, for *Les Rois maudits*.

### Main data

> **Since 31 December, in the afternoon:** people, places, terms and events are in one file, `settings/library.sqlite3`, with a daily copy (`.day`, `.day2`). The first four lines below, `…lua.names` and the series file are **no longer written**, except the text record of each book, once a day. What is left as files and why: [plan-implementation.md](plan-implementation.md), step 7. The table describes the older files, still used on a device without SQLite.

| File | What it holds | Written when | Can it be rebuilt without AI? |
|---|---|---|---|
| `sidecar/xray_cache.lua` (1.2 MB) | Everything shown for this book: its own analysis **plus copies of earlier volumes** | After every scan, edit or lookup | Yes, from the permanent record |
| `settings/books/<title>.lua` (0.5 to 0.9 MB) | This book's own analysis only. **The real master copy** | 4 seconds after a cache save | **No.** Only the AI could recreate it |
| `…lua.prev` | The same record, up to a day older | At most once every 24 hours, just before a save | Safety copy |
| `…lua.meta` | Save time, number of entries, book path | Right after the record | Yes |
| `settings/books/history/` | Earlier versions: daily, before a loss, before clearing, before a restore | At that moment | Safety copy |
| `…lua.names` | Names of the entries, to notice a loss | Right after the record | Yes |
| `settings/series/<slug>.lua` (2.5 MB) | Own analysis of **every** volume, in one file | When the book closes, the tablet sleeps, or 8 s after opening if outdated | Yes, except AI-shortened timelines |
| `settings/series/<slug>.graph.lua` (1.1 MB) | People, families, links, chapter summaries, your corrections and deletions | After a scan, an edit or a rebuild | **Partly.** Your corrections are also in `.mine` |
| `….graph.lua.mine` | Your corrections alone. Put back by themselves if the graph file is lost or damaged | Each time a correction changes | Safety copy |
| `….graph.lua.prev` | The graph, up to a day older | At most once every 24 hours | Safety copy |
| `settings/series/<slug>.facts.lua` (20 KB) | Verified birth dates, parents and marriages | By hand (added on 30 December) | No |

### Exports and small state files


| File | Purpose |
|---|---|
| `series/<slug>.ged` and `.xray.json` | Copy of the last snapshot the companion accepted |
| `series/<slug>.zip` | Manual export of both |
| `series/<slug>.scan.lua`, `.analyze.lua` | Progress of a paused series scan or relationship analysis |
| `companion_publish.json` | What was last sent, to avoid sending it again after a restart |
| `live_sync.json` | Number of the last website edit applied |
| `gemini_prompt_cache.json` | Reference to instructions kept on Google's side for an hour, so repeat scans cost less |
| `settings.json`, `config_backup.json` | Your settings and API keys |
| `sidecar/xray_entity_cache.cache` | Positions of the underlined names. Pure speed-up |
| `sidecar/xray_unit_cache_to_metric.cache` | Positions of converted units. Pure speed-up |
| `xray_cache.lua.stamp`, `.content` | Save time, and a fingerprint of the sheets, to detect changes without opening the big file |
| `kept_answers.json`, `answer_*.json` | Requests whose answer has not been read yet, and those answers |
| `scan_log.json` | The last 12 chapter scans, for the menu |
| `bg_*.json`, `dupe_res_*.json`, `sheet_fix_*.json`… | Raw AI answers waiting to be read. Those over an hour old are removed when a book opens |

## 3. What the cache is for

Reading and merging everything takes seconds on an e-ink device, and asking the AI costs money. So there are three layers:

| Layer | Purpose | Emptied when |
|---|---|---|
| **Memory** | Instant sheets and underlines while you read | The book closes |
| **Book cache** (sidecar) | Open the book ready to use, including earlier volumes | You clear it |
| **Permanent record** | Never pay the AI twice for the same chapter | You clear it (it then moves to `history/`) |

### Saving

```mermaid
sequenceDiagram
    participant P as Plugin
    participant C as Book cache
    participant R as Permanent record
    P->>P: apply verified facts
    P->>C: write stamps (time, fingerprint)
    P->>C: write to .tmp in small slices, then swap
    Note over P,C: pages keep turning during the write
    P->>R: 4 s later: own entries only
    Note over R: refuses to replace data with nothing,<br/>copies it first if entries vanish
```

If several saves arrive together, only the newest one is written. When the book closes, everything waiting is written at once.

### When a book loses data

Beside each permanent record, `<title>.lua.names` lists its entries. Before every save, `xray_volume_loss.lua` compares that list with what is about to be written.

- **What counts:** entries that are gone by name, even when as many new ones came, and a drop of 30% in texts, quotes and links. An entry the reader deleted, merged or renamed is not lost. Neither is a copy from an earlier volume.
- **Gone, or only without its notes:** an entry can still be listed thanks to an earlier volume while having lost what this volume said of it. The windows name the two kinds apart.
- **2 entries or more:** a dated copy goes to `history/`. **5 or more:** the reader is told too. If that copy cannot be made, the save is refused.
- **No spoilers:** entries from chapters not read yet are counted, never named, and a restored entry keeps its chapter. For another book of the series, only the number is given.
- **Copies kept per book:** 7 daily ones, 10 made before a loss, 5 made before a restore and 5 made before clearing. That is 10 to 20 MB per book at the very most.
- **Maintenance → Restore an earlier version of this book** shows what each version still has that the book lacks. "Put back what is missing" adds only that, and "Put back this book's notes too" also restores the notes of entries that are still listed. "Replace everything" puts the whole version back. Both copy the current analysis first (`xray_book_versions.lua`).

### Opening a book

1. Load `xray_cache.lua`. If it is missing or damaged, rebuild it from the permanent record, with no AI.
2. Apply the verified facts and remove duplicates.
3. After 0.5 s: put the lists in order and match timeline events to chapter pages.
4. After about 8 s: update the series file if needed, then re-copy earlier volumes if they changed.
5. After about 8 s: first contact with the companion.
6. After about 12 s: check whether the next chapter needs scanning.

## 4. When the plugin calls the AI

Every request goes to your primary model (`gemini-3.8-flash`), then to the secondary one (`gemini-3.5-flash-lite`) if it fails. **Only one request runs at a time.** It runs in a separate process that writes its answer to a file, and the plugin checks for that file every 2 seconds. A request that can wait gets a place in line (`makeRequestAsync` with `wait`), and an answer stays readable after the next request has started.

### Automatic

| Request | Starts when | Sends | Result goes to |
|---|---|---|---|
| **Next-chapter scan** (the main one) | You enter a chapter and the next one was never scanned | Chapter text, all known names, who appears in it | Cache, then graph |
| **Current-chapter extraction** | You reach a chapter with no data at all | Text read since the last extraction | Cache |
| **Duplicate check** | After a scan or extraction, for people then places | Names, short descriptions, recent text | A question for you, never applied alone |
| **Place coordinates** | After a scan, for new places, 15 at a time | Place names | Cache |
| **Book type**, **short-story collection?** | First time a book is opened | Title, author, contents | Cache |
| **Series detection** | The book's own metadata is not clear | Title, author | Cache |
| **Rebuild later history** | You corrected an entry | Passages after your correction | That entry |

### When you ask

| Request | From |
|---|---|
| Look up a selected word | The dictionary or X-Ray button |
| Full extraction, more characters, more terms, author | X-Ray menu and lists |
| Scan current, next or remaining chapters | X-Ray menu |
| Scan other volumes | Series menu (opens the other EPUBs in the background) |
| Find missing relationships, link between two people | Relationships page |
| Correct a sheet, a relationship, or "this name is someone else" | Edit page, relationships page, "Plus…" |
| Merge two descriptions, search duplicates | Duplicates tool |
| Timeline summary, rewrite one event | Timeline |
| Locate all places, summaries of earlier volumes | Places and series menus |

### An answer that was paid for is not thrown away

Each request is written in `kept_answers.json` when it starts, and its answer goes to a file of its own (`xray_kept_answers.lua`). When the book closes, the device sleeps, or another request goes first, the plugin only stops waiting: the request goes on. The same question later gets that answer. A chapter scan is recognised by its book and chapters, a series scan too, anything else by its exact text.

- When the book is opened again, an unfinished chapter scan is taken up first (`resumeKeptScan`), before anything new is sent.
- The answer of a chapter scan stays until its results are saved. After two readings without a save it is dropped, so a bad answer cannot block the book.
- Answers live three days. Pressing Cancel or "Stop the scan" does end the request.
- Not covered: a request whose connection is cut by sleep, or whose process Android kills. It is sent again.

**Seeing a scan.** The X-Ray menu has a line that says whether a scan runs, on which chapters and for how long, or when the last one ended. Tapping it shows the step, the last six results and a stop button (`xray_scan_status.lua`, `scan_log.json`). Every message about a scan starts with "X-Ray" and names the chapters.

### What a chapter scan sends besides the text

| Part | Content |
|---|---|
| List of everything known | Every name with its aliases. People also have age, birth and role. Only those who can be taken for one another have the start of their description (`confusablePeople`): same given name, a name or alias in common, or one known by the bare family name of the other |
| Notes on this chapter | A description of each person, place and term named in the text (`buildChapterPresenceNotes`) |

On volume 4, the list is about 19,000 tokens, down from 23,400 when everybody had a description.

### One chapter scan, step by step

```mermaid
sequenceDiagram
    participant R as Reader
    participant P as Plugin
    participant AI
    participant S as Files
    R->>P: enters chapter 10
    P->>P: chapter 11 already scanned? no
    P->>P: extract its text, page by page
    P->>AI: rules + known names (kept 1 h) + chapter text
    AI-->>P: JSON after about 60 s
    P->>P: check and repair the JSON in another process
    P->>S: people, places, terms, event, with page gates
    P->>S: relationships into cache and graph
    P->>S: mark chapter 11 as scanned
    P->>P: search duplicates, locate places
    P->>S: tell the companion
```

**Page gates.** Each fact keeps the chapter and page where it becomes visible. A chapter scanned ahead is already on the tablet but stays hidden. Verified against the book on 30 December: 43 of 44 stored quotes came from the right chapter.

## 5. The family graph

The graph is **fed, not recreated**. Each rebuild starts from the existing graph and adds each volume's people and relationships on top.

```mermaid
flowchart TD
    A[Existing graph] --> B[Add people of volumes 1, 2, 3, 4]
    B --> C[Add relationships of each volume]
    C --> D[Remove impossible links, your deletions]
    D --> E[Apply verified facts]
    E --> F[Save]
    F -.next time.-> A
```

Three things win over the AI, in this order: **your own corrections**, then **verified facts**, then **what the graph already contains** (for descriptions, the longest text wins).

It is rebuilt when a book cache is newer than the graph, when chapter summaries are missing, or on request.

### Relatives nobody recorded

Only marriages, parents and siblings need to be recorded. Everything else is worked out when the relationships page opens (`xray_kin_terms.lua`): in-laws, half and step family, uncles by marriage, up to "brother of the wife of the cousin". The rules and words are those of the website (`public/kin-terms.js`), so a change goes in both. The wife's mother and the father's new wife are two relations, even where one word covers both. When no mother is recorded, the father's wife is only "the wife of the father".

A recorded "Rival / Brother-in-law" shows only "Rival" once the tree proves the rest. Nothing is deleted from the data. Only people and marriages the reader has reached count. The AI is asked for the marriages, parents and siblings behind such a word when the text proves them.

## 6. Talking to the companion

### Sending

| | **Position** (tiny) | **Snapshot** (about 1 MB) |
|---|---|---|
| Contains | Book, chapter, page | The whole visible family tree plus sheets, places and chapter summaries |
| Sent when | 2.5 s after a page turn | First contact (unless nothing changed since last time), **new chapter**, new book, data changed, when the website asks, after a manual scan, after applying website edits |
| If it fails | Retried at the next page turn | Retried after 45 s at the earliest |

Before a snapshot, the plugin waits for pending saves, rebuilds the graph if it is out of date, keeps only what you may see at your page, converts it to GEDCOM (family tree) plus JSON (everything else), and sends it.

"Data changed" is decided from the graph's save time and each cache's fingerprint. That fingerprint covers names, texts, roles, dates, nicknames, coordinates, and the number of quotes, events and chapter summaries.

**People named in a chapter.** The AI lists the people of an event and forgets some. For the website's "this chapter" view, each chapter of the open book also carries `named`: the ids of everybody its text names, from the search made for the underlines (`xray_chapter_people.lua`). Only people already met are listed. A first name alone counts only when one person can have it, and a plain description ("the old man") never does. When the search ends after a snapshot was sent, one more snapshot follows.

**Places named in a chapter.** `named_places` does the same for places: the names found in the text, among the places already reached. The website's map shows them in the "this chapter" view, with those of its events and journeys.

**People on the page.** Each position also carries `page_people`: who is named on the page being read, in reading order (`peopleOnPage`). An empty list means nobody; the field is missing when the text was not searched yet, or when the reader is looking at another page than the one they are reading. A first name alone follows the one rule of the underlines (see "Names that become links"). The website adds these people to the current event and starts again at the next one. When the search ends after a page was sent, that page is sent again with its people (`companionNamesFound`).

**Events of the chapter being read.** The website gets them as the reader comes to them (`xray_chapter_events.lua`); the tree keeps them all. No event has a page, so its place is estimated: the text has named the people who are new in it, and the reader has passed three quarters of its equal share of the chapter. An event whose text names somebody not met yet waits for that person, and people not met yet are taken off the lists. The note, summary and quote about the whole chapter come at its end. One more snapshot follows each time an event is reached.

### Receiving

Every 60 seconds (an option you have switched on), and whenever a server answer says edits are waiting:

1. Ask for the list of edits not yet acknowledged.
2. Apply each one to the graph as **your** correction, so later scans cannot undo it, and to the open book's sheet.
3. Save, and remember the number of the last edit.
4. Send a new snapshot with that number, and the list of edits that could not be applied. The server forgets the first and keeps the others for you to see.

The same check tells the plugin when someone pressed Sync on the website: it then sends a full snapshot.

### The same detail changed on both sides

A website edit says what its page showed before (`base`) and when that page's data was made (`base_exported_at`). The plugin notes when a detail is changed on the device (`pins.<field>.on_device`). When the change here is the newer one (`xray_edit_clash.lua`):

1. This device's value stays. The other details of the edit are applied.
2. Both values go back through `failed_edits`, with the reason `changed_on_tablet`, and the Sync window of the website shows them.
3. Choosing the website's value sends the edit again with `force`, which is applied without a check.

A value written by the AI is never a clash, and aliases of both sides are combined. For an edit made here before 30 December, whose time is not known, only the values are compared. Relationships and deletions are not covered: the last one applied wins.

### What may change the master data

Only a scan (first or forced) and the reader's own edits bring in new facts. A rebuild, a sync or a page turn only puts the same facts together again; a new chapter can reveal people that were already scanned.

| Step | File |
|---|---|
| The AI sees the known links between the people named in the chapter. On a rescan it must judge each link this chapter once gave | `xray_corrections.lua` (`knownLinksNote`) |
| Each link, new person and correction must quote the chapter. The quote is looked up in the text, whatever the language, and the item is dropped when it is not there | `xray_evidence.lua`, `checkChapterEvidence` |
| A new family link that contradicts a known one is refused, unless the same answer also corrects the old one | `checkChapterEvidence` |
| Corrections: wrong link, alias of somebody else, two sheets for one person, not a person, wrong date, gender or occupation | `applyChapterCorrections` |
| They are remembered in `settings/xray/series/<slug>.corrections.lua` and applied again after every load, save and rebuild | `xray_correction_store.lua` |
| Found in an unread chapter: kept until the reader gets there | `activateReachedCorrections` |
| **Maintenance → Corrections made by the AI**: reason, quote and undo. An undone correction is never made again | `showCorrections` |

Order of authority: the reader's edits, then the verified facts file, then AI corrections, then the volumes.

A merge of two sheets cannot be undone automatically. The catch-up of missing relationships reads the notes, not the book, so its quotes are checked against the notes.

### Fix with AI

The button on a character's edit page, or on one link, sends only the passages that name the character.

1. The reader may write what is wrong, then chooses the chapter, the book or the series, never past the page being read. Each choice shows its approximate cost (`xray_fix_ai.lua`).
2. The passages are found on the device: whole paragraphs around the name and the aliases that belong to nobody else. When there are too many, the first ones, those matching the note and those naming other people are kept, up to 60,000 characters (`xray_passages.lua`). The text of earlier volumes is kept in `settings/xray/text/`.
3. Each proposed change must quote a passage that is really about this person (`readFixAnswer`).
4. The reader sees each change before and after, with the proof. What the reader chose before is left unchecked. Nothing is saved without approval.
5. Accepted changes take the same way as the website's edits and count as the reader's own (`applyApprovedEdits`). Refused ones are kept in the corrections file and are proposed neither here nor by later scans.

### Duplicates

Characters, places and terms can be merged from their list, in three ways.

| Way | How it works | File |
|---|---|---|
| Local scan | Same name, shared alias, same Wikipedia page, one name inside the other, one-letter spelling differences. No AI request | `xray_duplicate_finder.lua` |
| AI scan | Sends each entry's names, sex, role, birth and start of the text. No book text. Runs by itself after a scan only when the list has entries it has not seen | `duplicatesPrompt`, `runPostFetchDuplicateCheck` |
| By hand | Searchable list, tick any number, choose which to keep | `xray_merge_picker.lua` |

- `Finder.obstacle` keeps impossible pairs out of both scans: different ruler numbers, sexes or birth dates, relatives, or two people in the verified facts. By hand, it warns instead.
- A merge is saved at once, done in the family graph too (`mergeGraphPeople`), remembered in `entity_merges`, and done again after every rebuild.
- "Not the same" is remembered for the whole series, in the corrections file.
- A merge cannot be undone automatically.

### Two lists of characters

A character has an entry in the **book's list** (edit page, merging, underlines) and a person in the **family tree**. After each rebuild, anybody in the tree without an entry gets one (`adoptGraphPeople`), unless the name is already an alias of somebody listed: that is a possible duplicate, for the reader to merge.

On 30 December, 44 characters, 25 places and 96 terms of volume 4 were put back from the copy in `books/history/`. They had been missing from the list since 29 December, while the tree still had the characters.

### Descriptions and the family tree file

In the `.ged` file, the role, age and traits are written under the description. They are removed again when the file is read, and when an older tree is opened (`descriptionOfNote`, `cleanDescriptions`). Before, they stayed in the description and were added once more each time a whole family tree was received from the website. A description written by the reader is never cleaned.

### Names that become links

In the book and in sheets, a person can also be found by first name. A title alone never stands for a person (`PERSON_HONORIFICS`, `PERSON_TITLES`, `isTitleAlone`), and what follows "Count of" is a place, not a first name. Each text of a sheet keeps the targets of its own links.

The small words inside a name match in either case: "Charles de La Marche" is "Charles de la Marche". A first name alone is not underlined when another family name follows it ("Charles le Mauvais"), since it belongs to somebody who is not known by that full name (`OTHER_FAMILY_NAME`). That check is used only when KOReader's search accepts it (`_canLookAhead`).

### Text selected on a sheet

A long press on the bottom sheet selects text (`xray_sheet_selection.lua`). The menu can open the entry, correct or add a link, look the words up with the AI, or open KOReader's dictionary and Wikipedia. The AI then gets the text of the sheet, not the page being read. A corrected link is saved in the book's cache as `sheet_link_fixes`. It holds for that sheet in that book, survives a new description, and gives no link when the chosen person is not met yet or was deleted.

**A first name alone** has one rule, `resolveBarePersonMatch`, for the underline, a tap, and the people of the page: your own choice; else the only person who can be meant in this chapter; else the last of them named in full in the chapter; else the one it nearly always means so far; else nobody. The list of a whole chapter (`named`) is stricter and never guesses.

**Cost of a page turn.** The underlines are worked out while the page is painted. Only the names of the page on the screen are looked at, and who can bear a first name comes from an index made once (`_bareNameClaims`). On a slow device the work stops after 0.06 s: the page is shown, and the underlines follow in short slices. Measured on a computer with volume 4, over 53 pages: 13.4 ms before, 0.5 ms after, and 62 KB of memory to clean up per page instead of 930. After a change of layout, the names of the whole book get new page numbers in small slices. What is kept to answer quickly does not grow with the pages read and is freed when the book closes. `spec/xray_page_turn_spec.lua` counts the names examined.

### Places

A chapter scan asks for the coordinates of each place, and places still without any are looked up in the background afterwards. The list of places has a pin button that says how many are missing and asks for them again, including those the AI could not place before. A place's sheet says that it is a place, and whether it is on the map.

"Show on the map" on that sheet sends the whole place to the companion (`POST /api/live/show-place`), which shows it on the page that is open, even when the place is missing from the last snapshot. When no page is open, the tablet offers to open one. A place without coordinates is looked up first.

### Where the reader is

The page on the screen and the page that was read are two things (`xray_reading_position.lua`). The second decides what is revealed, what is scanned, and what the website shows.

- **Turning pages moves it**, up to three pages at a time.
- **A jump forward does not**, wherever it comes from. After a jump into a chapter the reader is asked: "I am reading here", "I am only looking", or "go back". Without a yes nothing is revealed, and the question comes back after 5, 15, 30 and 60 turned pages.
- **Known pages are free**: looking back and returning asks nothing.
- **Notes and end matter never count**, whether reached by a link or by turning the last page. The end of the story is the first closing title (notes, glossary, bibliography…) that no chapter follows.
- It is kept in KOReader's own settings of the book (`xray_reading_position`), written at the same moments as KOReader's last page, so the two agree at the next opening.

### When a person is first known

While a rebuild feeds the volumes, it notes which people each one contains and from which chapter (`PersonDates.note`). At the end, everybody gets the date of the first volume that contains them (`PersonDates.apply`), before merges are applied. Later volumes that were not fed keep what was known. Between two rebuilds, a date can only move earlier (`earlier_gate`).

34 people still have no chapter: volumes 1 and 3 did not record one for them. They are visible from the start of their volume. Their history cannot be used instead: it is incomplete and would show some of them much too late.

### Dead or alive

Each volume notes from which chapter somebody is dead (`person.died_from`, `xray_person_status.lua`). A view of the tree says "dead" only once the reader has reached that place, and holds back the date and place of death until then. A death is ignored when the person comes back in two or more later chapters of the volume, or when the sheet belongs to a namesake born more than 30 years apart. A status chosen by the reader always wins. The `.ged` file writes `1 DEAT` for every dead person, even without a date.

### Rebuilding the graph

A rebuild feeds every volume again, always in the same order (`utils.sortedPairs`), so the same books give the same graph. Loops that keep the first quote or label they find must not use plain `pairs()`. Every name listed for a person in the facts file is remembered as theirs, and the verified texts replace the wording of each volume.

### The menu

Everything except the zip is in one submenu, **X-Ray → X-Ray Companion**, right under Series.

- **Force Sync with X-Ray Companion** runs both directions at once and shows each step.
- **Open X-Ray Companion** shows the address as a QR code, to scan or copy. It makes no file (`xray_companion_open.lua`).
- **Maintenance → Export companion zip** makes the file for the public website, in the background.
- **X-Ray Companion Automatic Sync** turns the 60-second check on or off. Turning it on starts a first sync.

Requests wait in line. A newer one of the same kind replaces the one waiting, and every sender gets an answer.

## 7. What to fix next

*Checked again against the code and the tablet's files on 30 December, 15:00. Numbers never change, so a problem keeps its number once fixed. 10 to 14 are new.*

**How sure:** *Seen* = in the tablet's log or files. *Tested* = reproduced in a test. *Read* = follows from the code.

### Still to do, in this order

| Order | # | Problem | Effect for you | Effort | How sure |
|---|---|---|---|---|---|
| **1** | 5 | **The family graph is fed, never computed from zero.** What the AI said, the verified facts and your corrections end up in one file | A wrong merge or link can become permanent. Corrections are now proven, remembered and have their own copy, so the risk is lower than this morning | Large | Read |
| **2** | 6 | **Too many copies.** In volume 4, 884 entries are copies from earlier volumes. They now have a file of their own (`xray_cache.prior-….lua`), written only when they change, so a save writes half as much | They are still read when the book opens, and held in memory | Large | Measured |

Proposed, to do before 5: **entries do not say what they are.** People, historical figures, places and terms are in four lists, but an entry outside its list has no type, and the bottom sheet guesses it from its fields. Each entry would carry its type, and one place would say what each type can do (relationships, map, conversion, evolution).

**Why this order.** 5 comes before 6 because a wrong merge that becomes permanent is worse than a slow opening. Both are large and change how data is saved; they can now lean on working tests and on earlier versions of each book.

### Slow work

Measured on 30 December on a computer without JIT, with volume 4. The tablet is about 15 times slower.

| Work | Before | After |
|---|---|---|
| Notes of a chapter before a scan (`buildChapterPresenceNotes`) | 942 ms | 63 ms |
| Whole message for the website | 381 ms, and part of it done twice | 85 ms, in seven steps |
| Opening a sheet | 74 ms | 14 ms |
| Opening a list | 211 ms | 14 ms |

The results are the same, down to the character. The update of the website is made in short steps (`runInSteps`), with a pause in which a page can be turned; it tells the page of the moment it leaves, and starts again if the chapter changed. Still to do: progress messages for what takes more than a second on the tablet. The log gives the time of each sheet and list.

### Fixed on 30 December, in the evening

- **Labels of links (`xray_relation_text.lua`).** The graph joined every word the chapters used for a link, "A / B / C", under the date of the first one, so words of later chapters showed early. Each word now has its own place (`asso.aspects`), and the screen shows two short ones at most: those reached, family first, then the latest, and ties rather than offices. `linkText` gives the text shown; `rela` stays the full list and the identity of the link. What the reader writes is shown as it is.
- **Lone first names.** The only bearer with something written for the chapter no longer wins when the book names another one in full at least twice as often (`SPOKEN_OF_OFTEN` when the first is never named in full).
- **Problem 12, the old import.** Its mark no longer counts once the book has chapters analysed on this device.
- **Waiting for the AI (`xray_keep_awake.lua`): does not help on the Boox.** The tablet turns kernel sleep on 2.5 seconds after the last touch, with the screen on. One lookup took 23 seconds, of which the AI needed 5. The plugin asks Android to keep the screen on during a request, but the Boox system refuses ("WakeLock tag:WindowManager … is forbidden", seen on 30 December at 23:24), and it slept 6 seconds of the next 20. KOReader has no permission for another kind of lock. Only sound keeps the tablet awake: it did not sleep at all while the audiobook played. Other Android readers may accept the request.
- **Looking up one word.** Short thinking, 12,000 characters of samples in place of 60,000, and the search of the word through the book is made in the background, after the sheet is shown.
- **Coordinates of places** are asked in the background (`locateRealPlacesInBackground`).

- **Duplicates.** Two entries are merged at once, and the AI joins their texts in the background (`joinTextsLater`); it used to stop the screen for 4 to 7 seconds each time. The underlines and the website follow once, at the end of the review. An automatic check asks only about pairs with a new entry, with short thinking.
- **Old units and money (`xray_old_units.lua`), French only.** Leagues, toises, aunes, setiers, livres, sols, deniers and others, with numbers in words. A sum is told in the wages of a skilled craftsman of that time, from the year of the story. Wages of 1240 and 1610 come from d'Avenel, the others are rounded estimates. Without a year, nothing is said about a sum.
- **KOReader's bottom menu (`xray_menu_guard.lua`).** KOReader stopped five times on `readerconfig.lua:171`: a menu opened twice, or left on screen while the book closed. The earlier fix was a user patch, and the F-Droid version of KOReader never runs those.

Not a crash of KOReader: at 22:52 and 23:43 Android closed it for lack of memory while it was in the background.

### Fixed on 31 December

- **Search of old units.** KOReader's search gives up without a word on complex patterns, so nothing was underlined. The plugin now looks for the unit words alone and reads the number before them. In a French book it looks for French words only: 32 seconds became 5, and 61 measures were found in volume 4. Printed codes ("2-100-20300-1 livre") and the end of a longer word are left alone.
- **Measures on the sheet of a term.** "Lieue" or "Livre" has a sheet of its own, which hid the conversion. The sheet now begins with "In this passage" and the value of that very measure.
- **Categories of terms (`xray_term_category.lua`).** Shown in the reader's language. Chapter scans never asked for one; now they do. Older terms, and those called "Lore", are sorted once by the AI, a minute after the book opens; the answers are kept in `term_categories` of the book's cache. A later volume asks again for the terms it copies.
- **Words the reader underlines or not (`xray_reader_words.lua`), without AI.** A selected word whose sheet is chosen, or written by the AI, becomes another name of that entry and is underlined everywhere. "Do not underline" takes it away and can be undone. A word that can mean someone else, or a title alone, only counts at that place. Kept in the series corrections file as `said` and `quiet`, and applied again at each load.
- **One term, one meaning.** One sheet stood for all the hours of prayer, with the text of one of them. Chapter scans and the search for duplicates now say that members of one system (hours, ranks, coins, measures) are separate terms, and that a definition gives today's equivalent (`termIdentityInstruction`, in English for every language). Entries already written are not changed, and scanning again does not split them: a new term whose name is an alias of an old entry is still filed in that entry (`mergeSequentialChapterDelta`). To do: give it an entry of its own and take the alias away, except for a plural or another spelling. The lookup of one word does not have the rule about today's equivalent yet.
- **Hyphens.** A term in lower case joined to another word ("bas" in "là-bas") is not underlined; "demi-lieue" still is.
- **Two switches (`xray_switches.lua`).** "Pause X-Ray" stops everything that starts by itself: underlines, scans, checks, exchanges. The list `AUTOMATIC` names those functions, and any new one belongs there. "Use X-Ray Companion" stops every exchange with the website (`companionConfigured`).
- **A shorter request for each chapter.** The AI gets the full sheet line only of the entries the chapter names, and the bare name of all the others: about a quarter less text, and as many links in a trial on three chapters ([knowledge-graph.md](knowledge-graph.md), 4b). "Next chapter not scanned yet" is a new choice of the scan window.
- **"Evolution"** is no longer offered on terms. People and places keep it.
- **Looking up one word** shows a small notice in place of the panel, and the reader can go on reading.
- **Merging duplicates** and sorting categories were seen working on the tablet.

Known and left as it is: ordinary words that are also the name of a term ("sol", "chambre", "enceinte") are underlined in their everyday sense. Asking the AI was judged too expensive; the reader can stop each one.

### Written in the code for some languages only

The plugin must work for any book and any language. What a scan writes in the entries does; these lists do not:

| What | Languages | Without it |
|---|---|---|
| Old units and money, with the wages behind them (`xray_old_units.lua`) | French | Only the general conversion of units. The definition of the term gives an equivalent for chapters scanned from 31 December on |
| Prefixes and endings that do not make another word: "demi-", "ex-", "-là" (`xray_entityscanner.lua`) | French, a little English | A compound can lose its underline by mistake |
| Titles, honorifics, articles and filler words (`xray_utils.lua`) | English, French, German, Spanish, Italian, and a few words of Portuguese and Dutch | A title alone could be taken for a name |
| Names of categories, and buttons added on 30 and 31 December | French, English | Shown in English |

To look into: let the scan give the equivalent of each measure or time it meets, with the passage, in place of the lists. It must not cost another request.

### Memory and battery, measured on 31 December

- **Battery**, by Android's own estimate since the last charge (21 hours of screen on): screen 50 %, system 13 %, processor for Chrome 4 %, processor for KOReader with all its plugins 3 %. At rest KOReader uses about 1 % of the processor.
- **Memory**, same page, two minutes after opening: 170 MB for KOReader without X-Ray, 220 MB with it, 207 MB after the change below. The number beside the wifi icon is this one. Only 25 MB of Lua data are in use for KOReader and all its plugins; the rest was taken while the book opened and is kept for later use, as the system seldom gets it back. So the highest point is what counts. Volumes and the series file are now let go after 45 seconds without use, and each big file is cleaned up after once read (`xray_memory.lua`; the log says "XRayMemory"). The copies of earlier volumes weigh 1 to 2 MB, so problem 6 is not about memory.
- Android closed KOReader twice on 30 December for lack of memory, once when it held only 70 MB: the whole tablet was short.
- **Work for nothing:** any save of a book makes the family graph out of date, so writing the sheet of a term rebuilds it from four volumes (11 to 15 seconds, 6 times in ten hours). Only people, links and chapters feed it.

### Clean up, when convenient

- Two ways of importing a whole family tree remain: from an older server (yours sends a list of edits instead), and from a file (no menu opens it any more).
- A second AI path ("companion repair") can no longer be triggered.
- The code that asks the AI to estimate birth years is never reached: both callers run in silent mode, which only uses ages stated in the text.
- Two leftover files on the tablet: `series/<slug>.graph.lua.bak-trees` (0.9 MB, 25 December) and one `companion_http_….req`.

### Already done, all on 30 December

| # | Problem | What was done |
|---|---|---|
| 1 | A new chapter sent only the page, so the website kept the old view | A new chapter sends a full snapshot |
| 2 | A lost answer could block updates until the book was reopened | Requests wait in line and every sender gets an answer |
| 3 | Website edits that failed were deleted anyway | Failed edits stay on the server and are shown to you |
| 4 | Coordinates, birth dates, nicknames and quotes did not count as changes | They are in the fingerprint |
| 5, in part | AI mistakes and your corrections lived in one file | Scans correct proven mistakes, and your corrections have their own safety copy. The rest is above |
| 7 | AI answer files were left behind | Those over an hour old are removed when a book opens |
| 8 | A second AI request threw away the first answer | Requests wait in line. Closing the book was problem 13 |
| 13 | Closing the book, sleeping, or looking a word up ended the running AI request, which was sent and paid again | The request goes on and its answer is kept. See "An answer that was paid for is not thrown away" in section 4. Not yet seen on the tablet |
| 9 | "Already scanned" depended on the page number | A chapter is also recognised by title and number |
| 14 | People were recorded as known too early: 74 of 224, most of them as "volume 1". A spoiler when going back to an earlier volume | Each rebuild takes the dates from the volumes themselves (`xray_person_dates.lua`), so a wrong date no longer stays. Nobody is written into the list of a volume that does not contain them |
| 11 | 182 tests failed on this PC, so the code that saves the data was changed without a safety net | All 1,920 tests pass and all test files are in the full run. One is skipped because it needs Linux. See "Running the tests" below |
| 10 | A book could lose part of its analysis unnoticed | A loss is noticed by name, a copy is kept, the reader is told, and an earlier version can be restored. See "When a book loses data" in section 3. What caused the loss of 29 December is still unknown |

Also fixed the same day, found while using the plugin:

| Problem | What was done |
|---|---|
| The whole book was written again every 12 seconds, about 670 MB in 97 minutes: estimated birth years against verified facts that call them unknown | Such people are not estimated, and another round only follows progress |
| Scanned chapters were sent to the AI again, and paid for, after a change of layout, when the title page of a part was opened | Title pages of parts ask for nothing, and a chapter is known by its title or number (`chapterHasEvent`) |
| A sheet took seconds to open, a list about three | Preparing the links no longer walks through the whole plugin, entries whose names are not in the text are left out at once, and a list works out each entry once. On a computer without JIT: sheet 74 to 14 ms, list 211 to 14 ms, same results |
| Jumping to a later chapter counted as having read everything before it: spoilers, and a paid scan | Only turned pages move the reading position. See "Where the reader is" in section 6 |
| Places of the current chapter were missing from the map: their page was compared with the reader's without converting it to the present layout | `collectCompanionPlaces` asks the same question as the rest of the plugin (`is_gate_unlocked`), and each place reached sends a snapshot |
| The place of a chapter named all its places from the first page | For the chapter being read, it is the place of the last event reached, and journeys come as they are made |
| A chapter that always failed was asked for again without end: the count of two retries started over each time | Retries are counted per chapter: three requests at most |
| A scan failed after sleep, because the time asleep counted in its five minutes | Only time awake counts, and the next chapter waits for the device to wake up |
| 44 characters, 25 places and 96 terms of volume 4 were missing | Put back from the copy in `history/`. The cause is problem 10 |
| People in the tree without an entry, so without a pencil | They get one after each rebuild |
| Role and age repeated in 205 descriptions | Removed when the family tree file is read. Older trees are repaired when opened |
| Links in a sheet opened nothing, or the wrong sheet | Each text keeps its own targets |
| A title alone ("Princesse", "Comte") was linked to one person | Titles alone are never links |
| Dead people shown as alive on the website: Louis X, Philippe IV, Clément V and 20 others | The website reads full dates, and the plugin keeps the chapter of each death. See "Dead or alive" in section 6. Needs one forced sync after the update |
| Details learnt in later chapters could show in a sheet | Each detail keeps the chapter it comes from and stays hidden until then |
| A scanned update for "Portefruit" could go to "Messire Portefruit", who has that name as an alias. In a story collection, it could go to the namesake of another story | A real name now wins over an alias, and stories stay apart (`index_entity`) |
| Scanning an earlier volume dated its people with the volume being read | They get their own volume (`mergeChapterDeltaRelations`) |
| The edit box of a text that is still hidden started with "---" | It starts empty |
| The same detail changed on the tablet and on the website: the website won without a word | The newer change made here stays, and the website asks which one to keep |
| "Charles de La Marche" was not recognised, and "Charles" alone led to Charles de Valois | Small words match in either case, and a first name followed by another family name is not linked |
| Relationships without proof, and corrections undone by the next scan | See "What may change the master data" and "Fix with AI" in section 6 |

### Running the tests

From the `xray.koplugin` folder: `luajit tools/spec_runner.lua`, or with one file as argument. A full run takes about a minute. On Windows, `spec/support/windows.lua` gives each run its own folder in place of `/tmp` and sends commands to Git Bash. `spec/support/json.lua` is used when `dkjson` is not installed. None of this is part of the plugin on the tablet.

### For the reader to decide

Four people are still counted twice in the tree: Comte de Flandre, Louis de Bourbon, Sire de Joinville and Isabelle de Poitiers. They can be merged from the duplicates review. Isabelle de Poitiers must never be merged with Isabelle de France, Queen of England: she is her niece.

## 8. Suggested steps

**The plan for January is in [plan-2027-01-data-and-tree.md](plan-2027-01-data-and-tree.md):** one store for all data, the tree computed from it, story collections, and the way existing data is brought over. It takes in the steps below.

0. **Give each entry its type** (section 7), so that sheets and buttons no longer guess.
1. **Separate the graph into layers (5).** Keep "what the AI said per volume", "verified facts" and "my corrections" apart, and compute the graph from them every time.
2. **Stop copying earlier volumes (6).** Store each volume once and join them when reading, as the Évolution page does.
3. **Clean up.** Remove the unused code listed in section 7.

The website has its own list, in section 8 of [architecture-companion-app.md](../../xray-companion/docs/architecture-companion-app.md).
