# Paper trial of the data model

*31 December 2026. Fifteen hard cases with invented people, tried on the model of [data-model.md](../data-model.md) before any code of the plugin.*

`trial.py` fills a small SQLite base in memory for each case and asks what the reader sees at several chapters. It is a throw-away, not part of the plugin. `python trial.py --draft` runs the same cases on the first draft.

**First draft: 5 wrong answers, in 4 cases. Corrected model: none, out of 40 questions.** The expected answers were written by hand. They check the model, not the AI: every fact is given correctly from the start.

## What the trial changed

| Found in | What went wrong | Correction |
|---|---|---|
| 3, 9 | A marriage ended in chapter 9, or an ally turned enemy in chapter 11, **vanished from the earlier chapters**: the old row said "replaced", wherever the reader was | The new row says what it `replaces`, and counts only once it is reached. Rows are added, never changed. This also suits the sync |
| 3 (seen while writing the case) | The end of a marriage stood in the row known from chapter 2: a spoiler | The end is a new version of the link, with its own position |
| 11 | After undoing a wrong merge, what had been learnt in the meantime stayed with the wrong person | Each statement keeps the name the text used (`named_as`), so it finds its owner again |
| 14 | A role corrected by the reader in chapter 5 stayed for ever, whatever the story told later | Two kinds of fields. **Fixed** (birth, sex): the reader's word is final. **Changing** (role, description): it holds until a later chapter brings something new |
| 7, 15 (seen while writing the cases) | "Book 1, chapter 3" is not enough with several stories or two series | The position names the **story**, and the reader has a place in each story |

## The cases

| # | Case | What is written | What the reader sees |
|---|---|---|---|
| 1 | Half-brothers | Two `parent` rows each | Nothing in ch. 2; "half-brother" from ch. 4, when the second mother is told |
| 2 | A father revealed later | `parent` believed (ch. 1), `parent` by birth (ch. 20) | "Believed father" until ch. 20, then the real one. His other son becomes a half-brother that same moment, without being written |
| 3 | A marriage annulled, then a second | `union`, its second version with an end (ch. 9), a second `union` | Wife, then former wife; her father is the former father-in-law |
| 4 | Cousins who marry | `parent` rows and one `union` | Both words: cousin and wife. Her mother is aunt and mother-in-law |
| 5 | An adopted heir | `parent` adopted, later `parent` by birth | Both fathers, each with his word |
| 6 | A godfather | `tie` with three words | "Godfather and godson" on the graph, no family link |
| 7 | One name in two stories | Two entities, each with its story | Only the one of the story being read |
| 8 | "His uncle", explained three volumes later | `kin` said, then the missing `parent` rows | "Uncle (said by the book)", then simply "uncle" |
| 9 | An ally who becomes an enemy | `tie`, then its second version (ch. 11) | Allies in ch. 5, enemies in ch. 11, allies again on a second reading |
| 10 | A spy, and two leagues at war | `member` believed (ch. 3), `member` real (ch. 15), `tie` between groups | In one league only until ch. 15, then in both, the first marked "believed" |
| 11 | A wrong merge undone | `same`, then its refusal by the reader | Each gets back what was said of him, even after the merge |
| 12 | The stranger is the king | `same` from ch. 20 | Two people until ch. 20, then one, with both names |
| 13 | The murderer behind the mask | A participant known from ch. 14 | Only the victim until then |
| 14 | A correction, then a new chapter | The reader's row replaces the AI's; ch. 9 adds another | The corrected role, then the new one. The corrected birth date stays |
| 15 | One person in two series | One entity, rows from two stories | What each series says, never beyond the page reached there |

## What the trial does not say

- **How often the AI gives the right rows.** A wrong position remains a spoiler. Only real chapters will tell.
- **Undoing a merge when both people are called by the same name** in the text: `named_as` cannot tell them apart. Those statements must be shown to the reader.
- **Speed.** That is step 1 of the plan, on the tablet.
- **Descriptions.** A text written while two people were merged mixes both. It cannot be split; the last text before the merge comes back.

## Sync

`sync_trial.py` tries the rules of section 6 of the model with two or three simulated devices: 12 cases, 23 checks, none wrong. Two rules came out of it:

- **After an old copy is put back, a device needs a new name.** Under the same name, the two sides end up different and neither can tell.
- **Joined people have no direction.** With "this one becomes that one", two opposite joins made at the same time would turn in circles.
- **Changed afterwards:** in case 10, "one scan counts" would throw away good links, as two scans of a chapter find different ones. The model now keeps both. `sync_trial.py` still shows the first rule.

## Which book is open: `reading_trial.py`

*Added on 31 December, in the afternoon.* Thirteen questions about an earlier volume opened again, a volume left unfinished, a scan made ahead, and a collection read out of order.

**First rule: 5 wrong, four of them spoilers. Corrected rule: none.** What is visible starts from the book that is open. `python reading_trial.py --draft` shows the first rule.
