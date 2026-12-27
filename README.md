# ontology-term-validate

Catch ontology identifiers that are **correctly formed and mean the wrong thing**.

`NCIT:C5189` and `NCIT:C51899` differ by one character. The first is
*Breast Extraskeletal Osteosarcoma*. The second is *Radical Cystoprostatectomy*.
Both are real, both parse, and a schema validator accepts either. If your code
writes the first while its label says the second, nothing fails — the identifier
is valid and the label is just a string.

That exact defect sat in a published GA4GH Phenopacket example until it was
corrected in November 2026
([ga4gh/phenopacket-schema#451](https://github.com/ga4gh/phenopacket-schema/issues/451)).
The issue that reported it suggests adding identifier/label validation so that
unrelated but syntactically valid identifiers are caught automatically. This is
that check.

## What it does

Finds `(identifier, label)` pairs in a source tree, resolves each identifier
against [EBI OLS4](https://www.ebi.ac.uk/ols4), and classifies every pair:

| Result | Meaning |
|---|---|
| `OK` | the written label matches the ontology's current label. Labels are compared by their letters and digits in every script (NFKC, case folded); space, punctuation and case are ignored, and so are the trade mark and service mark signs and the marks that only select a glyph (variation selectors). A raised digit is a digit, because `cm²` and `cm³` are different names: a footnote mark on a name (`Microcephaly¹`) gives a `MISMATCH` |
| `SYNONYM` | matches an exact synonym rather than the primary label — reported distinctly, never folded into `OK` |
| `MISMATCH` | the identifier resolves to a **different** term than the label claims |
| `OBSOLETE` | the ontology has retired the term, and what is written is its label, its former name or one of its synonyms |
| `UNRESOLVED` | the lookup did not answer — **cannot determine**, not "clean" |

```console
$ ./ontology-term-validate.sh examples/mismatch
ontology-term-validate 1.6.0
scan roots     : 1
files read     : 1
pairs found    : 1
distinct CURIEs: 1
resolver       : https://www.ebi.ac.uk/ols4/api
unlabelled ids : 2 distinct identifiers in YAML with no label beside them — NOT checked

MISMATCH — CURIE resolves to a DIFFERENT term than the label written (1):
  NCIT:C5189  written='Radical Cystoprostatectomy'  ontology='Breast Extraskeletal Osteosarcoma'
      at terms.yaml:5

SUMMARY ok=0 synonym=0 mismatch=1 unresolved=0 obsolete=0 pairs=1
VERDICT MISMATCH — exit 1
```

## Install

One shell script, Bash and Python 3.9 or newer. No packages, nothing to build.

```bash
git clone https://github.com/aquaduct-data/ontology-term-validate   # script, self-test, examples/
cd ontology-term-validate
```

The script alone: `curl -fsSLO https://raw.githubusercontent.com/aquaduct-data/ontology-term-validate/main/ontology-term-validate.sh`, then `chmod +x`.

## Exit codes

Designed so that **"I could not check" can never be mistaken for "I checked and
it is fine."**

| Code | Meaning |
|---|---|
| `0` | no mismatch and nothing unresolved. It still lets pass retired terms (`OBSOLETE`), synonyms, pairs set aside (`not id-shaped`, `not a label`, `start unclear`), identifiers with no label beside them (`unlabelled ids`) and folders not read (`skipped dirs`, `linked dirs`): read the header |
| `1` | at least one `MISMATCH` — the defect class above |
| `2` | usage or environment error |
| `3` | **empty scan** — zero pairs found. Unknowable, not clean. |
| `4` | no mismatch, but something was `UNRESOLVED` or a file could not be read — cannot determine |

Exit 3 matters more than it looks. A scan that finds nothing looks identical to
a scan that finds nothing wrong, so it gets its own code and its own words.

## What it reads

`.java .rst .yaml .yml .json .md .mdx .markdown .txt .py .proto .kt .rs`
`.ts .tsx .js .jsx .mjs .cjs .mts .cts .obo .tsv`
Endings are matched in any letter case; in a folder, any other file is not read.
A file named on the command line is read whatever its ending, with the line
patterns only (`ontologyClass(...)` calls, `id:` / `label:` lines) if it has none of these.

`ontologyClass("ID", "label")` calls, Java builder chains
(`.setId(...).setLabel(...)`), `id:` / `label:` pairs in YAML and reStructuredText
literal blocks, `name [ID]`, `ID ! name`, tables, and JSON, which is parsed
**structurally** because a Java-shaped pattern matches the wrong neighbouring
string (JSON that does not parse falls back to the line patterns, below). Rust, and
JavaScript/TypeScript with Markdown, each have their own reader, described below.
Space around a quoted identifier (a no-break or zero-width space, or a left-to-right or
right-to-left mark, too) is stripped and the pair is judged; space inside the identifier
gives no pair. A no-break space in a file that is not UTF-8 is not recognised: the file
is read with replacement characters, and the byte is not a space.

The tool skips entire `.html`, `.vue` and `.svelte` files,
including script blocks, even when named directly. It lists relative paths
under **skipped files** and in the JSON `skipped_files` array. Their identifiers
are outside the scan counts. If these are the only files, the scan is empty
(exit 3). In a mixed scan, the verdict covers only files read.

A file the tool did not read is named in the header (`files NOT read`, with the
reason) and in `files_not_read` in the JSON (reasons in `files_not_read_reasons`):
exit 4 unless there is a mismatch, also with `--tolerate-unresolved`. Reasons: it
cannot be opened; a folder cannot be listed; a NUL byte, or a UTF-16 or UTF-32
mark that does not decode; a pipe, socket or device (never opened); JSON that
does not parse and holds an identifier-shaped token (its line-pattern pairs still
count); an exception in that file (its class is the reason). A failure
anywhere else, or an `--offline-map` that cannot be read, prints one line on
standard error and exits 2, never 1. A file with a UTF-16 or UTF-32 mark is
decoded as that. A file that is not valid UTF-8 (Latin-1, say) is read with
replacement characters; with an identifier-shaped token in it, it is named in the
header (`files not UTF-8`) and in `files_not_utf8`. That alone changes no exit code,
but a label that lost a character this way is `UNRESOLVED`, never `OK` or `MISMATCH`.
Two scanned folders with a file of the same relative path are reported as
`root-1/…` and `root-2/…`.

Not read, but **counted**: build and dependency folders (`build`, `dist`,
`target`, `node_modules`, `venv` and the like), and links to folders (never
followed, since a link can lead back to where it stands; also one that points
into the same scan root). When one of them holds files of a type this tool reads,
the header says so (`skipped dirs : N directories NOT read …`, or `linked dirs`)
and `--json` lists them (`skipped_dirs`, `linked_dirs`), so a project whose terms
live in generated output is not reported as an empty or a clean scan without a
word. This changes no exit code. Point the tool at such a folder directly to read it.

### Python, Java, Kotlin, JSON, proto and reStructuredText

**New in 1.6.0.** A run that passed can now fail. A call split over two
lines could lose its label. A Python dictionary could lose the whole pair.

```python
{"id": "HP:0001250", "label": "Sei" "zure"}
Node(label="Sei" + "zure", id="HP:0001250")
ontologyClass("HP:0001250",
              "Seizure")
```

Python is parsed, never run. The reader follows nested dictionaries and
keyword arguments, and still reads parenthesised pairs of strings in data
tables. An unpacking, computed key or numeric key leaves an explicit
`id` and `label` in the same dictionary visible.

```java
builder.setLabel("Seizure")
       .setOther(true)
       .setId("HP:0001250");
```

Java and Kotlin read setters in either order on one chain. `setName` never
overrides `setLabel`. Another receiver, a semicolon or a call that is not a setter
(`build()`) ends the chain; an identifier left without a label is counted as
unlabelled. Character literals do not supply labels. The readers handle quoted strings, Java text
blocks, Kotlin raw strings, joined strings and calls with type arguments.
Calls inside comparisons remain visible between `<` and `>`.

After reading Python, Java or Kotlin, the checker looks for any remaining
`("HP:0001250", "Seizure")` and `setId("HP:0001250").setLabel("Seizure")`
patterns on a line. Java setters can also span lines. This catches Python
`case` patterns and successive pairs on a single chain. If only this fallback
sees a call inside a Kotlin template, it judges the label as spelled, `$kind`
included, which can give a false `MISMATCH`. Each occurrence of an identifier is
counted once. A pair repeated in one file is judged once, at its first line.

In Python, Java and Kotlin the line patterns also check examples inside each
string literal and each comment separately. A commented-out call can give a
`MISMATCH`. An identifier in one comment or string cannot borrow a label
from another.

```kotlin
Node(id = "HP:0001250", label = "Seizure")
term {
    id = "HP:0001250"
    label = "Seizure"
}
```

Kotlin also reads named arguments in one call and simple assignments in
one brace block. In all three languages, any call with exactly two positional
arguments pairs a full identifier with a constant string, including strings
split across lines or joined with `+`. For example,
`names.put("HP:0001250", "Seizure")` is read, and a wrong name there is a
`MISMATCH`.

For a computed second argument, the call name must suggest a term (as for
scripts below) and the expression must contain a nonblank string other than
an identifier, an interpolated string or a string the reader cannot decode.
So `makeTerm("HP:1", format("Zirli %s", kind))` gives `value-not-read`.
With `kind`, `5` or `List.of("HP:10")` instead, the reader only counts the
identifiers. Setters, named arguments and dictionary fields already identify
the label, so a variable alone there still gives `value-not-read`.

In JSON the two fields must be in one object. The last value of each key
wins, including `id` and `label`. Earlier identifiers count as unchecked.
An `id` with a `name` alone is counted. In JSON, Python and Kotlin fields,
a category-shaped label gives way to a nonblank name. For example,
with `label="Phenotype"` and `name="Seizure"`, the checker judges `Seizure`.

If a Python, Java, Kotlin or JSON reader cannot parse a file, the checker
names the file under `lexer warnings` (`lexer_warnings` in the JSON report)
and tries the old line patterns on the whole file. This includes JSON
that exceeds the nesting limit (`nesting too deep`). These patterns can miss
pairs and cannot reliably tell where a string, comment or object ends.

In proto and reStructuredText the line patterns are unchanged. These include
`id:` and `label:` on nearby lines at the same indentation.

In all six formats, each known identifier found without a pair counts once
where it occurs, even if it was checked somewhere else. Read `unlabelled ids`
in the header and `unchecked` under `py_ids`, `java_ids`, `kt_ids`, `json_ids`,
`proto_ids` and `rst_ids` in the JSON report. Comments and examples inside
strings count too. The count alone does not change the exit code. With no
pairs the scan still exits 3.

**Limits.** These readers cannot follow variables, tell which object a method
returns or work out what branches run. A Kotlin block with control statements
can hide the boundary between assignments, so the reader leaves those
assignments unpaired. Repeated `id` or `label` fields in Python and Kotlin
are ambiguous. With repeated setters, only the direct pairs described
above are checked. When a category-shaped label sits beside several names,
the last written name is used.
A one-line mapping in proto or reStructuredText is counted only.
A computed identifier may only be visible in pieces. Where a label clearly
belongs to an identifier but needs a variable, formatting or interpolation,
the pair ends `UNRESOLVED` (`value-not-read`), even with
`--tolerate-unresolved`. So does a non-string JSON label.

### YAML

```yaml
nodes:
  # a list item: the commonest layout
  - id: HP:0001250
    label: Seizure
  # an id that is not the first key of its item
  - alt_names: [Fits]
    id: MONDO:0007947
    label: Marfan syndrome
# a plain mapping
term:
  id: "NCIT:C5189"
  label: "Breast Extraskeletal Osteosarcoma"
```

An `id:` is paired with the `label:` in the **same mapping**: at the same
column, within three lines, and never across the start of another list item.
A double-quoted value has its escapes decoded (`"\u03B1-…"` is read as the
Greek letter), and a comment after a quoted value is not part of it.

The same accounting as for Rust applies to `.yaml` and `.yml` files: every
identifier with a known prefix is found by a plain search of the text, and is
either paired at that exact position or counted in the header
(`unlabelled ids : N … in YAML … NOT checked`). The ends of a link
(`source: HP:…`, `target: MONDO:…`) have no label beside them, so they are
counted there and not judged.

**Limits.**

- A flow mapping is paired only when `id` and `label` each start their own
  line, at the same column. `{id: HP:…, label: …}` on one line is counted as
  unlabelled.
- A label more than three keys away from its `id:` is not paired; it is counted
  as unlabelled. Comments and deeper values between them do not count.
- A label written over several lines is read only in double quotes that open on
  the `label:` line. In any other style the pair ends `UNRESOLVED`.
- A tag, an anchor or an alias (`label: !!str Seizure`, `label: *name`) is read
  as part of the label and gives a false `MISMATCH`.

**Two notes on standard error.** Neither changes the exit code: look for them in the log.

- `the label nearest this id is not in its mapping, not used`: a simpler search
  would have taken a label from outside the mapping that holds the id (a `label:`
  after the `}` that closes a flow mapping, say). Look at that line of the file.
- `using legacy YAML sibling search`: the file could not be followed (a tab in
  the indentation, a quote or bracket that never closes, or a closing bracket
  that was never opened), so the simpler search was used for it, or for the
  document in it that could not be followed.

### `name [ID]`, `ID ! name`, OBO files and tables

**New in 1.5.0: a run that passed can now fail.** `name [ID]` (YAML, Markdown)
and `ID ! name` (also `.txt`) are now read in files that 1.4.0 already opened,
and `.obo` and `.tsv` files are read for the first time. Look at the new
mismatches before you act on them: see the limits below.

```yaml
biome: rangeland biome [ENVO:01000247]
is_a: ENVO:00000428 ! biome
```

| Written as | Read in |
|---|---|
| `name [ID]` | YAML values, Markdown lines, list items and table cells |
| `ID ! name` | `.txt`, YAML, Markdown and OBO, also after a key (`Phenotype: ID ! name`) |
| a term's own `id:` and `name:`, and the comment of `is_a`, `relationship` and the other tags that point to a term | `.obo` |
| columns `id` and `label`, or `subject_id` and `subject_label`, likewise `object_` and `predicate_`, in any order and any case | `.tsv` |
| columns `id` and `name` (also `subject_name` and so on) without a label column, when the file proves it (below) | `.tsv` |

Each identifier in these files is paired or counted (`unlabelled ids`), as
in YAML. In a table that is judged, a row whose cells do not fit the header (cut off
before the name, a cell lost between identifier and name, cells too many, a quote that never closes, two identifiers in the `id` cell) ends
`UNRESOLVED`: exit 4, never a quiet pass. So does an OBO line with a `!` comment,
or a `name:` line, whose qualifier cannot be read.

**`id` and `name`, the usual node table of a knowledge graph.** `name` can also be
a role, a file or a sample, so the table has to prove it: at least three different
identifiers must carry their own name or an exact synonym, more than half of those
that could be looked up, and more than half of the different names written. Then every row is judged, and a wrong name among
right ones is a `MISMATCH`. Otherwise no row is judged; the header says
`name column not proven: 2 of 9 fit`, and `--json` lists the table under
`tsv_name_columns_not_proven`. If failed lookups could change that decision, its
rows are `UNRESOLVED` (exit 4). In the public node tables tried, all but 3 of 367
names fitted.

**Limits.**

- **Read the line `name column not proven`.** A table whose names slipped by one
  row fits as badly as a table of samples, and gets no mismatch. One with fewer
  than three known terms is never judged.
- A row with fewer cells than the header is read only when the name stands right
  beside its identifier. Elsewhere it is `UNRESOLVED`, also when only empty cells
  at the end were left off. A row that lost a cell in the middle but has the right
  number of cells cannot be told from a good one, and neither can a short row whose
  name is lost and whose next cell now stands beside the identifier.
- A name with `;` or `|` in it is read only when the whole cell is a name of the term.
  Elsewhere it may be a list: the row is `UNRESOLVED`.
- A column of notes with a blank header is ignored. When such a row has an identifier
  and no name, it is `UNRESOLVED`: its cells may have shifted. A row with no identifier
  is counted in the header (`tsv rows … NOT read`) and changes no exit code.
- An empty name cell is counted, not reported. In a table that is not proven, no row
  is reported, except one with a quote that never closes.
- After a table with `label` in the same file, a table with `id` and `name` is not
  read: its rows are `UNRESOLVED`.
- Of a list in running text, `a [ID], b [ID] and c [ID]`, only the first is read.
- When words stand before the name in `name [ID]` (`Samples of rangeland biome`),
  or after it in `ID ! name`, and the rest is the term's own name, the pair is set
  aside and counted (`start unclear`). Words on the other side give a false
  `MISMATCH`: `rangeland biome samples [ENVO:01000247]`.
- Ordinary words before an identifier in brackets can be taken for its name:
  `as reported before [HP:0001250]` gives a false `MISMATCH`. So can a comment
  after `!`, as in `Fixed: HP:0001250 ! label corrected`.
- Not read: `ID !name` without the space, `id: ID ! name` in YAML, Markdown lines
  that contain a backtick, code blocks, and a name split over two lines.
- In brackets, the identifier of a citation (`[PMID:…]`, `[DOI:…]`) is never
  taken for a term.
- `relationship: RO:0015007 PATO:0000461 ! …`: when the relation is written as an
  identifier and the file does not define it, or gives it two names, the comment cannot be split into the
  relation's name and the term's. The line is counted, not checked.
- A qualifier `{…}` followed by anything but the `!` comment or the end of the line
  is one that cannot be read, also on a tag whose name is not checked (`xref`).

### A category beside a name

Knowledge graphs often write three things beside an identifier:

```json
{"id": "CHEBI:3001", "label": "ChemicalSubstance", "name": "beclomethasone"}
```

Here `label` is the node's category, not the term's name. When a `label`
is written like a class name (`ChemicalSubstance`, `Disease`, `Protein`) and a
`name` sits beside it in the same object, the **name** is checked and the label
is not. The tool says how often it did this
(`label deferred to name: N` in the header, `label_deferred_to_name` in
`--json`), because it is judging something other than the field called
`label`. With no `name` beside it, the label is judged as written. This applies
to JSON and to YAML.

### Rust

Rust source writes terms in shapes the others cannot see, so `.rs` files get
their own reader and nothing else. It finds string literals with a lexer, the
way the compiler does: plain, multi-line and `\`-continued strings, raw strings
(`r"..."`, `r#"..."#`), char literals and nested block comments.

```rust
HpoTermData::from_str("HP:0000574", "Thick eyebrow", "excluded")  // identifier, then label
HpoTermDuplet::new("Delayed ability to sit", "HP:0025336")        // label, then identifier
#[case("Y-linked inheritance", "HP:0001450")]                      // test-case attributes too
OntologyClass { id: "SO:1000183".to_string(), label: "...".to_string() }
ModeOfInheritance {
    hpo_id: "HP:0000006".to_string(),        // fields sharing a stem: hpo_id / hpo_label,
    hpo_label: "Autosomal dominant inheritance".to_string(),  // disease_id / disease_label
}
```

Two literals count as a pair only when they are **adjacent arguments**. Text in
a following `.expect("...")`, or in the next tuple of a list, is never borrowed.

Order is decided per argument list. A flat table that alternates —
`["HP:..", "label", "HP:..", "label"]`, or the same thing label-first — is read
in the order its first entry sets, all the way along. Otherwise an identifier
takes the literal after it; and if that one call has a plausible label on *both*
sides, that occurrence passes when either is the term's label. The allowance
belongs to that one occurrence and never excuses the same pair elsewhere.

An inline struct — `Ref { id: "..", label: ".." }`, opened and closed on one
line — keeps its fields to that line. It never takes a label from the struct
around it, and it does not stop the outer struct finding its own.

A JSON object written inside a string literal (`r#"{"id": "..", "label": ".."}"#`)
is read as JSON.

**Every identifier is accounted for.** Each identifier with a known prefix
inside any string literal or comment is found by a plain search of the text,
independent of the reader, and ends in exactly one place: paired with a label
at that exact position, or counted in the header
(`unlabelled ids : N … NOT checked`). A clean verdict is never mistaken for
every identifier having been looked at. The count is by occurrence: an
identifier paired in one place and bare in another is counted for the bare one.

**Limits.** Read a Rust `MISMATCH` before acting on it, and do not read a clean
result as proof.

- Identifiers must be colon form. An underscore form would turn every
  `NM_000138.5` into a pair. `HP_0001250` is counted as unlabelled, never paired.
- A positional argument beside an identifier is *assumed* to be its label, so
  a call that passes a gene identifier and then a transcript accession yields a
  pair that is not one (a false `MISMATCH` for a known prefix, `UNRESOLVED` for
  `HGNC`). The message of an `assert_eq!` is not taken for a label.
- Code inside comments is read, as the other extractors do: a wrong pair in a
  commented-out line is reported. A comment's label is never paired with an
  identifier outside it. In commented-out code the `id` and its label are paired
  only when both are inside one `/* */` block, inside one trailing `//` comment,
  or in `//` lines that follow each other with no line between them, not even an
  empty one. They are not paired when the lines are commented twice (`// //`, or
  `//` inside `///`), or when prose with a lone brace stands between them in a
  commented-out struct. Such an identifier is counted as unlabelled, and the
  verdict can still be OK.
- **Before 1.4.0** a label in a comment or a neighbouring struct could pass a wrong
  label as `OK`. Run Rust source checked with an earlier version again.
- Byte and C strings (`b".."`, `br".."`, `c".."`) are bytes, not text. They are
  never paired; an identifier inside one is counted as unlabelled.
- A string or block comment that never closes is reported in the header
  (`lexer warnings`), and everything after it is searched for identifiers but
  not paired.
- An identifier at the end of `f("HP:..", "label", "MONDO:..")` has no label
  after it and is left unpaired — counted as unlabelled, not checked.
- Not paired, and counted as unlabelled: `"HP:.." => "label"` outside a
  `hashmap!{ }`, such as the arm of a `match`, and a `label:` field more than
  three lines from its `id:`.
- A pair whose "identifier" has a lower-case unknown prefix and no digit
  (`"enable:sort"`) is set aside as not identifier-shaped, printed in the
  header and listed in the JSON report. It is not judged.

### JavaScript, TypeScript and Markdown

Script files get their own reader too, and nothing else. It reads:

```ts
const shelf = [{ id: 'HP:0001250', label: 'Seizure', selected: false }];
const term = { hpoId: 'HP:0001250', status: 'observed', hpoLabel: 'Seizure' };
const c = ontologyClass('HP:0001250', 'Seizure');
const d = new OntologyClass().setId('HP:0001250').setLabel('Seizure');
const ABBREVIATIONS = {
  'HP:0000006': 'AD',   // Autosomal dominant inheritance
};
const STATES = {
  Mild: 'observed;HP:0012825', // Mild (HP:0012825)
};
```

and in Markdown, link text that ends in an identifier —
`[Ventricular septal defect HP:0001629](https://...)`, also when the line breaks
before the identifier — and the script shapes above inside fences tagged
as JavaScript, TypeScript, JSX, TSX or JSON (`js`, `ts`, `json5` and the like)
or untagged.

Each shape is narrowed until what sits beside the identifier is a name and not
just some text:

- A pair is made **within one object**. A label key is `label` or `name`; a
  longer key (`hpoLabel`, `diseaseName`) counts only when what comes before it
  matches what comes before `id` (`hpoId`, `diseaseId`). `parentLabel` beside
  `id` is someone else's label.
- A call is read only when the function's name says it makes a term
  (it contains `ontology`, `term`, `curie`, `concept`, `phenotyp`, `disease` or
  `hpo`), and only with exactly two string arguments. `track('HP:..', 'click')`
  is not a pair.
- A `// Name (ID)` comment is read only at the end of a line of code that
  itself contains that ID.
- A template string with `${...}` in it is never a label.

The same accounting applies: every identifier with a known prefix in these
files is counted, and is either paired at that exact position or printed as
unlabelled. A prefix spelled as the ontology spells it (`HP:`) always counts. In
another case (`hp:`) it counts in script files only with a digit in the local
part, and for `hp`, `go` and `so` only with exactly seven digits; in Markdown any
case counts.

**Limits.** Read a `MISMATCH` from these files before acting on it.

- `name` beside an identifier is taken for the term's name, so
  `{ id: 'HP:..', name: 'Save' }` is reported as a mismatch. Only a
  name starting `btn-` (`'btn-x'`) is skipped.
- The comment that ends an identifier-keyed entry is taken for the name
  whatever it says (`// TODO`). Only `// legacy` is not: then the value of the
  entry is taken for the name.
- Markdown link text before an identifier is taken for the name
  (`[see HP:..](...)` reads as "see").
- Not read: a pair split between two statements, `id = '...'` assignments, and
  a table from an identifier straight to its name with no comment.
- JSX text with an apostrophe in it makes the reader lose that line, and it
  says so in the header.
- An identifier with an escape in its prefix or before its colon (`'HP\x3a0001250'`)
  is not counted; one with an escape later is counted only up to the escape.
  Neither gives a pair.

## Text that is not a name is set aside

Two strings side by side are not always an identifier and its name. In test
code especially, the second is often another identifier, a number or a field
name: `("CL:0000127", "cell_type")`, `("HP:0001166", "HP:0040064")`,
`("CHEBI:1", "0.35")`. None of these can be a *wrong* name, because none is a
name, so they are not reported as mismatches. They are **set aside, counted
in the header (`not a label`) and listed in the JSON report with the reason**:
(In Rust the reader does not pair an identifier with a number, or with another
identifier written with a colon, in the first place; those show up under
`unlabelled ids` instead.)

- another identifier (colon form, or `PREFIX_digits` with a prefix this tool
  knows)
- no letter in it at all
- the identifier itself written again, whatever the punctuation
- the bare name of an ontology (`NCBITAXON`)
- a lower-case `word_with_underscores`, **but only when the term resolves and
  neither its label nor a synonym is written that way**. Sequence Ontology
  names (`missense_variant`) and the Gene Ontology roots are written with
  underscores, so those are judged like any other name. If the identifier
  cannot be looked up, the pair stays `UNRESOLVED`.
- a single character
- a lower-case **field word** — `name`, `label`, `id`, `type`, `object`,
  `subject`, `predicate`, `category`, `evidence`, `value`, `key`,
  `description`, `title`, `text`, `source`, `target`, `xrefs`, `synonyms` —
  **but only when no term of that identifier's ontology is called that word.**
  The tool asks the lookup service once per word and ontology. NCIT has terms
  called *Source* and *Subject*, so beside an NCIT identifier those two words
  are judged, and a swap of the two is reported. If the question cannot be
  asked, the pair is judged.

Every other single plain word is **still judged**: `"tissue"` beside the
identifier for lung is reported, because it may be a wrong name.

**What this can hide.** The field-word check asks whether a term of the
identifier's *own* ontology has that name. A field word that is the real name
of a term in a *different* ontology, written beside the wrong identifier, is
set aside and not reported as a mismatch. A field word that is only a
synonym of another term in the same ontology is also set aside. It is not silent: it is counted in
the header and listed in the JSON report under `not_a_label_pairs`. **Read
that list** when the count is not zero. A word written with a capital
(`Source`) is always judged.

Measured on twelve public projects with the first five kinds: 72 mismatches
reported before, 22 after, and every one of the 15 real ones kept. The last
two kinds (single character, field word) were measured on six of those
projects: one went from 50 to 27 and one from 3 to 0, the other four did not
change, and every real one was kept.

## Options

```
--json <file>            also write a machine-readable report (includes the unlabelled counts,
                         skipped folders and the deferral count)
--offline-map <file>     resolve from a local TSV instead of the network
                         (identifier, label, synonyms separated by |, and optionally
                         the word obsolete in a fourth column)
--no-network             make every live lookup fail, to prove fail-closed behaviour
                         (an --offline-map is still used)
--tolerate-unresolved    downgrade exit 4 to 0 when the only trouble is a lookup that did not
                         answer or an unknown prefix (pairs still print as UNRESOLVED). A term the
                         service says does not exist, an unread label or file still exit 4
--timeout <seconds>      per-request timeout (default 25)
--version, -h, --help    print the version, or the usage (on standard error), and exit 0
```

`--no-network` exists so you can watch the tool refuse rather than trusting that
it would. A check you have never seen fail is indistinguishable from `exit 0`.

## In CI

```yaml
- name: Ontology identifiers resolve to the labels we wrote
  run: ./ontology-term-validate.sh src/ docs/
```

Treat exit 3 and 4 as failures too. If the scan found nothing, the check did not
run; if a lookup did not answer, you do not know.

## What it does not do

- **It does not validate schemas.** Use your schema validator for that; this
  only answers whether an identifier means what the surrounding label says.
- **It does not check that the term is the *right* term clinically.** It checks
  agreement between an identifier and its label. A pair can agree and still be
  the wrong concept for the sentence it sits in. That judgement is yours.
- **It does not cover every ontology.** It resolves what OLS4 serves. OMIM, for
  instance, is not served there and comes back `UNRESOLVED` — reported as
  cannot-determine, not as a pass.
- **It needs the network**, unless you give it `--offline-map`.

## A retired term

A term the ontology has retired reads `OBSOLETE` only when the lookup service
flags it as obsolete; a label that merely begins with "obsolete" is not enough.
For a flagged term its label, its former name (the label without the leading
"obsolete ") and any synonym read `OBSOLETE`, so a retired term written by an old
synonym is not passed as a live `SYNONYM`. Any other text is a `MISMATCH`.

## Testing

```bash
./ontology-term-validate-selftest.sh
```

Use `--offline-only` to skip live lookups. The public bundle omits the
optional generator, so the self-test prints `NOT RUN` for the 300 generated
files. All other offline cases still run. Most cases run offline against a fixed
map (`--offline-map`); 4 make live lookups when the network is available. The
`SELFTEST SUMMARY` line gives the counts. Offline cases run the YAML sample and
the example output above exactly as printed. Every classification has a case that
**plants the defect and requires the tool to report it**, so a passing suite
means the detector still bites.

## Try it

Two tiny synthetic trees ship with the tool, so you can watch both outcomes
before pointing it at your own code:

```console
$ ./ontology-term-validate.sh examples/clean      # every pair agrees -> exit 0
$ ./ontology-term-validate.sh examples/mismatch   # the defect above  -> exit 1
```

CI runs both on every push, and requires the second one to fail.

## Data

Reads source trees. Never writes into the tree it scans, unless you point `--json` there. No patient-derived data
of any kind, and none is accepted: this tool looks at identifiers and labels in
code and documentation, not at records about people.

Network traffic is to EBI OLS4, a free public read-only API. No credentials, no
cost, no telemetry.

## Provenance

Built while contributing corrections to the GA4GH Phenopacket Schema. It was
written because a wrong identifier in a published example could not be caught by
any existing check, and it has since found two further terms in published
examples that the ontology had retired (`EFO:0000221`, `EFO:0000222`).

Prepared with AI assistance, disclosed in the commit history.

## Licence

BSD-3-Clause, the same licence as the GA4GH Phenopacket Schema. See
[LICENSE](LICENSE). Copyright (c) 2026, Aquaduct Data Strategies LLC.
