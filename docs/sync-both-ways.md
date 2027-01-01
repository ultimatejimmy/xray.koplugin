# Rows in both directions

*Step D of [plan-website.md](plan-website.md). 31 December 2026, reviewed by the session that keeps the website: this is what was agreed. It adds to [sync-rows.md](sync-rows.md), which does not change unless said here.*

## What D is, and what it is not

**D builds and tries the way back: rows made on the website reach the tablet.** The page goes on as today, edits included, until step E.

Why not edits as rows at once? The page shows the old files until E. An edit would then have to be written twice, as a row for the tablet and as a patch for the page: two masters, which is what this work wants to end. **Edits become rows at the moment the page reads rows, in one switch.**

| | After D | After E |
|---|---|---|
| The page shows | The old files | The rows |
| An edit | Goes by the numbered list, as today | Is a row, at once in the server's library |
| Rows made on the website | Only by tests, on copies | Every edit |
| "Earlier versions" | As today | Can be looked at, not put back |

## 1. The website is a device

It has a name of its own, made once and kept in its library: `site-` and 12 characters at random. Its rows are `site-…:1`, `:2`, without holes. A library made again takes a new name.

`GET /api/live/rows` says it, beside what it holds: `"own": "site-0123456789ab"`. **Its rows never go back there**: that name is not in `held`, and the tablet leaves it out of `restart`, `after`, `upto` and `count` (`400 own_rows` otherwise). Part 1 says instead what the tablet has of them: `"has": { "site-…": 90 }`.

## 2. The way back

`POST /api/live/rows/news`, same token.

```json
{ "format": 1, "schema": 2, "from": "tablet", "held": [ { "device": "site-…", "number": 85, "made_at": 1798700000 } ] }
```

`held`: all that the tablet has, in the form of the first answer.

```json
{ "format": 1, "schema": 2, "own": "site-…", "upto": { "site-…": 90 }, "count": { "site-…": 5 },
  "rows": { "fact": { "columns": ["id", "…"], "rows": [["…"]] } } }
```

- Same form as a part. `name.key` is not in it: the tablet makes it.
- **Always whole, in one answer.** Nothing new: `upto`, `count` and `rows` are `{}`.
- No `current` tables: only the tablet writes those.
- The tablet writes all of it or nothing. **First take, then give.**
- **An old copy was put back on the server**: the tablet holds more of its rows than it does. The server takes a new name and says it in `own`. The tablet asks from the start, and gives back the rows of the old name.
- `409 own_rows_differ`: the same number, another row. Nothing is touched, a person has to look.

When: at the first contact of a session, with each package, and when the answer to a page turn says `"rows_waiting": true`. No timer of its own.

## 3. What the tablet does with them

1. What is changed on the screen and not written yet is written first.
2. The rows go into the library, with the ids they have. A row held already is ignored. **A row that breaks a rule is kept**, never refused: refusing it would make the two sides differ.
3. The volumes and the tree they touch are read again.

The same for the server.

## 4. An edit, as rows (used from E, tried in D)

All with `source` = `reader`. **A row that corrects another takes the place of the row it replaces**, or the mistake would come back when the reader looks at an earlier chapter. Only something new takes the place of the reader.

**A role, a job, a description: the reader says which** (decided on 31 December). When the old value was first said in an earlier chapter, both programs ask: "Correct everywhere" or "From here on". The first is a correction: it `replaces` the rows that say the old value, at the place of the first. The second is something new: a row at the place of the reader, that replaces nothing. No answer: from here on, so that nothing is told too early. In the same chapter: a correction, without asking. Nobody is asked about a death (news), being alive after all, or what never changes (`fixed_fields`): corrections.

| Edit | Rows |
|---|---|
| A field: job, place of birth, description… | A `fact`. It `replaces` the rows whose value the page showed for that field, all of them when a later scan said it again, and takes the place of the first |
| A field emptied | `decision` of kind `withdrawn` for every row of that field in reach, with `reader` in `other` |
| Several values: phrases | A `fact` for each new one, `withdrawn` for each one that went |
| Main name | A `name` of kind `main`. The old one stays as a name, unless the reader takes it out |
| A name added, taken out | `name` of kind `alias`; of kind `refused`. Added again: the `refused` row is withdrawn first |
| Sex | `sex` = `M` or `F`; the rows of `gender` are withdrawn, or the two could disagree. The word is chosen when it is shown, in the language of the page |
| Dead | News of the story: `status` = `dead` at the place of the reader, replaces nothing. `death_date`, `death_place` when known |
| Alive after all | A correction: `status` = `alive`, and the date and place of death withdrawn |
| A new person | An `entity` of the series, its `name`, and `fact` `kind` = `person` |
| A person deleted | `decision` of kind `deleted`, with what the device held in `other` |
| First appearance, earlier | Only the first name is withdrawn and written again at the new place: a name learnt at chapter 12 stays there |
| First appearance, later | The names before the new place are withdrawn and written again there |
| An event of a life | `event` with the note `life`: title, summary, date, passage. The person as `who`, the place as `where` |
| A parent, a spouse, a brother or sister | `link` of kind `parent` (`birth`), `union` (`marriage`), `kin` (`sibling`) |
| Another tie | One `link` of kind `tie`, with both words |
| A link changed | A new `link` that replaces the old one, at its place |
| A link taken out | `withdrawn` for its row and for those that are `part_of` it |

One edit is one transaction. Each link is checked with `may_link` before it is written: refused when typed, never when received.

## 5. The same thing changed on both sides

No clock. The rule is in [model-cases.md](model-cases.md), with its cases: three programs find the same conflicts.

- Until the reader chooses, both programs show the same one: the view's usual order.
- To choose is an edit like any other: one row that replaces both.
- `view:conflicts()` gives them.

Today the tablet's newer value wins and the website shows the refused one. The result is the same for the reader, minus the clock.

## 6. To be done on the tablet before E

**Corrections made in the tree must be rows.** Today some are kept beside the library's rows, in the notes of the tree: on the real library, 15 corrected fields of 7 people, of which 11 have no row of the reader. The website would not show them. They become `fact` and `name` rows with source `reader`.

For E, the comparison should therefore look at **every field shown**, not only at who is there.

**Names taken out in the tree. Decided by the reader on 31 December:** they go from the tree and the website, and still open the sheet when touched in the book. So they are not `refused`: a `decision` of kind `name_hidden`, with the person in `subject` and the name in `other`, at the first name of the person. Taken back by `withdrawn`. A name taken out on the website stays `refused`, as today: there it goes from the book too.

## 7. Where it stands, 31 December

| | Plugin | Website |
|---|---|---|
| Rows in both directions | Done, on the tablet | Done, not deployed |
| Both real programs, on copies | 22 kinds of edits: each shows in the tree of the tablet, nothing else changes. Breaks, lost answers, an old copy put back on either side, 22 rounds of random changes: 18,757 rows, and the same view on both sides | |
| Conflicts | Done, with cases | Done |
| Edits as rows | Every kind reaches the sheet and the tree | Done, no page uses them yet |
| The place of a correction | Done, the reader is asked | To do with E |

Nothing changes for the reader until E.
