# Cases for both programs

[`model-cases.json`](model-cases.json) holds small invented libraries, questions about them, and the right answers. The plugin and the website each run it on their own code. **Two programs that agree on every case follow the same rules.**

| | |
|---|---|
| Made by | `luajit tools/make_model_cases.lua`, from the code of the plugin |
| Kept true by | `spec/xray_model_cases_spec.lua`: it fails when the plugin no longer says what the file says |
| Answers written by hand | 133 of 316 (`by_hand`). The plugin must agree with them before the file is written |
| Tried by a third program | [`check_cases.py`](model-trial/check_cases.py), written from this page: the same 316 answers |

Everybody in it is invented. It may be published.

## The file

```
{ format, version, model_version, rules, cases: [ { name, why, entities, rows, questions } ] }
```

- `rules` is `model_rules.json`.
- `rows` has one list for each table of `xray_store_schema.lua`. A column that is not there is empty.
- `entities` gives a name to the ids, to read the case. Questions use the ids.
- A question is `{ ask, at, …, answer }`. `at` is `{ story, chapter, at, whole }`: the open story, the chapter, how far into it (0 to 1), and whether the reader chose "whole book". No `answer` and `answer_is_nothing`: nothing is known.
- `ordered` says whether the order of a list is part of the answer. If not, it is sorted: by bytes (UTF-8), links by id.
- `row`, for `fact`: the id of the row that gives the value.

## The questions

| `ask` | Answer |
|---|---|
| `known` | Is this entity known here? |
| `entities` | Main names of everybody known, of one `kind` if given |
| `main_name`, `names` | Its name; all its names, the main one first, then in the order they are met |
| `stands_for` | The id that stands for all those joined to it |
| `one` | Are these two one and the same here? |
| `fact` | The value that holds for a field; only of one `story` if given |
| `facts` | Every value of a field that has several |
| `by_story` | The value of each story, the open one first, then backwards |
| `links` | Links with both ends known, of a kind or of an entity if given |
| `events`, `parts` | Events of the open story, by their place, then `made_on`, then `number`; the moments of an event, in order |
| `took_part`, `said_in` | Who or what is recognised in an event; the words of the text for it |
| `conflicts` | What the reader said in two ways on two devices: the entity, the field or link, the rows. See below |
| `may_link` | `yes`, or the reason why such a link is refused |
| `tree` | Families, ties and words **at this place**. A family: `parents > children`. A tie: `from > to: word (words that are part of it)` |

## The rules, in short

**What is in reach** depends on the open story:

| Rows of | Reached |
|---|---|
| The open story | Up to the place. All, with "whole book" |
| An earlier volume of the same series | All |
| A later volume | Nothing, ever |
| Another story of the same book | Up to its `reading` row. Only about entities whose scope is `book`, `series` or `library` |
| Another series | Up to its `reading` row. Only about entities whose scope is `library` |
| Not listed in `reading` (the last two) | Nothing |

**Which rows stand.** A row is gone when a `decision` of kind `withdrawn` names it, at any place. It is also gone when a row that replaces it (`replaces`) is in reach. A row that was replaced does not come back when the new one is withdrawn.

**Joined entities.** Each standing link of kind `same`, unless its nature is `not`, makes two entities one. The smallest id stands for all, compared as text: `tablet:10` comes before `tablet:9`. The main name is that of an entity no `same` link starts from. After a `not`, a row with `named_as` goes to the entity of the pair that has that name, when the one it was written for has not. When both have it, the row stays. A `refused` name is not a name of that entity, whichever was written first. For a link, `named_as` is about its first end.

**Known.** An entity is known when one of its names is in reach, and it was not deleted (`decision` of kind `deleted`).

**Main name:** among the main names, the best source, then the latest. `refused` names are taken out. So are those a `decision` of kind `name_hidden` names in `other`: hidden from the tree and the website, while the book may still say them. Never the main name. Names are compared without the space, tab and line breaks at their ends, and in small letters, in any script:

- A no-break space at the end is kept: `trim()` in JavaScript would drop it.
- Each letter by itself, from the Unicode table. `toLowerCase()` agrees, but for two: `İ` gives `i`, and `Σ` always gives `σ`, also at the end of a word.

**Which value holds.** Sources from the weakest: `ai`, `import`, `verified`, `reader`.

- Fields in `fixed_fields`: the best source, then the latest place.
- Other fields: the latest place, then the best source.
- Still equal: the greatest `made_on`, then the greatest `number`. **Never `made_at`**: a clock may be wrong.

The latest place: the open story after the earlier volumes, these after other stories of the book, these after other series; then the number of the volume, the chapter, how far into it.

**The tree** is made from the links that stand at the place, with the entities that stand for others (`Tree.at` in `xray_tree.lua`).

- Every `union` is a family, even without a child.
- A child is in the family of each two of its parents joined by a `union`. A parent in no such pair has a family alone with the child: having a child together does not make a couple.
- Links `kin` of degree `sibling` hold together groups of brothers and sisters: one family without parents for each group.
- A `tie` with `part_of` is another word for that tie, not a tie of its own.

**Conflicts**, without a clock. Two standing rows of the reader, made on two devices, that say two different things about:

- one field of one entity: at any place for `fixed_fields`, at the same place for the others. Never `quote` nor `first_mention`, which hold several values;
- its main name;
- one kind of link between the same two entities.

And they started from the same row: their chains of `replaces`, followed back to the first rows, meet. If neither replaces anything, they are a conflict too, except for `tie` and `word`: two people may have two ties.

A deletion holds in `other` what its device had of the others, `device:number` with spaces between. A row of the reader about that entity with a greater number was not seen: a conflict too.

A `withdrawn` decision with `reader` in `other` was asked by the reader, who emptied the field. If another device had put something else in the place of that value (their chains meet), it is a conflict: `emptied` is the decision, `rows` what stands.

## Not in the file yet

- The words for uncles, cousins and in-laws: they come with paths for any language (step 9).
- Sync: `model-trial/sync_trial.py` has those cases. They become part of this file with step D.
