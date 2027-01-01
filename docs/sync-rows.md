# Sending the rows to the website

*Step C of [plan-website.md](plan-website.md). Beside the package, which does not change. On the tablet: `xray_companion_rows.lua`.*

Measured on a copy of the real library: 17,000 rows, 3.5 MB of JSON. So the tablet sends **what the server does not hold yet**, from the first day. The first time, that is everything, in parts.

## When

After a package was accepted, and once in each session at the first page turn the server answers (again after ten minutes if it failed): what an earlier session could not send goes then. Never before, and never instead of it. A failure here changes nothing for the page. One transfer at a time.

## 1. What do you hold?

`GET /api/live/rows`, same token as the rest.

```json
{ "format": 1, "schema": 2, "held": [ { "device": "tablet", "number": 1240, "made_at": 1798700000 } ] }
```

`held`: for each device, the greatest number and the `made_at` of that row. `[]` at the start.

- `"package": false` in this answer told the tablet to stop sending files. Since 1 January 2027 it never does, and no longer reads this.
- **404**: a server without this. The tablet does not ask again before KOReader is started again.
- Another `format` or `schema`: the tablet sends nothing.

## 2. The rows, in one part or more

`POST /api/live/rows`

```json
{
  "format": 1, "schema": 2,
  "from": "tablet", "transfer": "1798700000-4821", "part": 1, "last": false,
  "restart": [],
  "after": { "tablet": 1240 }, "upto": { "tablet": 1310 }, "count": { "tablet": 70 },
  "current": { "book": { "columns": ["id", "title"], "rows": [["b1", "Two"]] } },
  "rows": { "fact": { "columns": ["id", "made_on"], "rows": [["tablet:1241", "tablet"]] } }
}
```

| Field | Meaning |
|---|---|
| `transfer`, `part`, `last` | Parts are numbered from 1 and come in order. A new `transfer` throws away one that was not finished |
| `after`, `upto` | From which number (not included) to which one (included), for each device. The same in every part |
| `from` | The device that sends. `current` is taken only from the device that sent the first one; another gets `409 other_device`, until there is a rule for two tablets |
| `count` | How many rows of each device the whole transfer holds, counted in the library. The server counts before it writes, and answers `409 incomplete` if it differs |
| `restart` | Devices whose rows the server must drop first: an old copy was put back on the tablet. The row of the number held is then another one, or is not there at all, when the copy is older than what is held. `after` is then 0. Or the library was made again under a new name: the device is then only here |
| `current` | **In part 1 only.** The tables of the present state, whole: they take the place of those held |
| `rows` | Rows only ever added. A row already held is ignored |

- **No new row, but the present state may have changed:** one part, `last` true, `current` whole, `rows` empty. It is sent after every package.
- `reading` is the place in each book when it was last saved here. For the open story, the position sent with each page counts.
- The tables and their columns, as data: [store-schema.json](store-schema.json), made from `xray_store_schema.lua`.
- `columns` once, then one list for each row. An empty column is `null`.
- **`name.key` is not sent.** It is made from `text` and may be made again on the tablet. The table of the server has no such column.
- `current` holds `series`, `book`, `story`, `chapter`, `reading`, `kin_word`, and of `housekeeping` only the rows whose `key` is `person`, `named` or `names_met`.
- `named`: owner = the id of a chapter row, value = `{ "people": [ids], "places": [ids] }`, entities named in the text of that chapter. Only chapters reached. Joined entities may be there under either id.
- **A word of a tie that ends** (`link` rows of kind `tie` with `part_of`): a further part with the same `word_from` and `nature` = `ended`, at the place where the story breaks it. The word holds before that place and not from there on. A later part with the same word and no `nature` means that it holds again. The order of the rows says nothing: a change belongs to the part with the same word, in the order of its place. `word_both` of the tie ends with the same word. Such a part is never a word to show.
- **A link changed by the reader from a place on**: every word of that side that stands gets an `ended` part, each new word an ordinary part, all at that place with source `reader`; the row of the tie stays as it is, and `note` / `passage` of a new part are the reason of the change. A scan of that same chapter does not bring the word back, a later chapter can. Family ties are only corrected everywhere.
- `names_met`: owner = the id of a person, value = `{ "names": { "<name as in its row>": [story id, chapter, share of it] } }`, the first place where the story uses each name, main name included. The website has no text, and some names come from history only. A name that is not there was not found up to the chapter reached; a person without a row was not searched. Only the chapters of the story count, not the lives some books print after it.
- **Moments and journeys** (`event` rows with `part_of`) have a place inside their chapter: 0.75 × (rank − 1) / how many. An estimate, as the AI gives no page. Their event, which tells the whole chapter, stays at its end. So a part may be in reach before its event is, and a part that names somebody not known yet is to be left out.
- A part holds 1,000 rows at most.

**The server keeps the parts aside and writes them all in one transaction when `last` is true**, or none of them.

| Answer | Then |
|---|---|
| `200 { "ok": true, "received": 1 }` | The next part |
| `200 { "ok": true, "held": [...] }`, after the last part | Done |
| `409 { "error": "...", "held": [...] }`: a part is missing, or `after` is not what is held | The tablet stops. It asks again after the next package |
| Anything else | The same |

The reasons of a refusal: `missing_part`, `not_what_is_held`, `incomplete`, `other_device`, `other_version` (409); `bad_form`, `unknown_table`, `unknown_column`, `bad_rows` (400). The transfer is then dropped.

### When the sender has another name

| Case | How it is told | Answer |
|---|---|---|
| The file was damaged and a daily copy took its place: the plugin takes a new name and goes on | The device that sent before is in `upto`. It is in `restart` too when the copy is older than the last transfer | Accepted: it is the same library. The new name is remembered |
| The library was made again from nothing | The device that sent before is in `restart` and not in `upto` | `409 other_device`. The file of the server is put aside by hand |
| A second tablet with another library | The same as above: nothing tells them apart | `409 other_device` |

## What the server must not do

- Show these rows, or send them to the browser, before step E. They hold chapters the reader has not reached.
- Print them. Counts only.
