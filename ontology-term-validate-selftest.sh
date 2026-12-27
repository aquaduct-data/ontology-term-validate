#!/usr/bin/env bash
# Selftest for ontology-term-validate.sh
#
#   ontology-term-validate-selftest.sh [--offline-only]
#
# This is the real deliverable alongside the tool: proof that the validator
# BITES. Every case asserts both an exit code and the presence (or absence) of
# specific lines in the report.
#
# EXIT CODES
#   0  all cases passed (hermetic + network, or hermetic only under --offline-only)
#   1  at least one case FAILED
#   3  network cases were SKIPPED because OLS4 was unreachable. This is loud and
#      non-zero on purpose: a skipped network case must never read as a pass.
#      (--offline-only makes the skip deliberate and exits 0, with a banner.)
#
# NO `grep -q` ON A PIPE ANYWHERE. grep exits at the first match, the producer
# takes SIGPIPE, and under `pipefail` a genuine match reads as no-match. Every
# assertion below writes the report to a file first and then scans the file.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="${OTV_TOOL:-${HERE}/ontology-term-validate.sh}"
case "$TOOL" in
  /*) ;;
  *) TOOL="$PWD/$TOOL" ;;  # the generator runs from the temporary directory
esac
OFFLINE_ONLY=0
[ "${1:-}" = "--offline-only" ] && OFFLINE_ONLY=1

[ -x "${TOOL}" ] || { echo "selftest: tool not executable: ${TOOL}" >&2; exit 1; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/otv-selftest.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT

PASS=0; FAIL=0; SKIP=0

ok()   { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && sed 's/^/        | /' "$2"; }

# assert_exit <expected> <name> -- <tool args...>
run_tool() { # -> writes $WORK/out, returns tool exit code
  "${TOOL}" "$@" > "${WORK}/out" 2>&1
  return $?
}

has()    { grep -F -- "$2" "$1" > "${WORK}/.hit" 2>/dev/null; [ -s "${WORK}/.hit" ]; }
hasnt()  { grep -F -- "$2" "$1" > "${WORK}/.hit" 2>/dev/null; [ ! -s "${WORK}/.hit" ]; }

# ── fixtures ─────────────────────────────────────────────────────────────────
mkdir -p "${WORK}/good" "${WORK}/bad" "${WORK}/unresolved" "${WORK}/empty" \
         "${WORK}/synonym" "${WORK}/unknownprefix" "${WORK}/451"

cat > "${WORK}/good/Good.java" <<'J'
class Good {
  void x() {
    OntologyClass a = ontologyClass("HP:0001250", "Seizure");
    OntologyClass b = OntologyClass.newBuilder().setId("NCIT:C51899").setLabel("Radical Cystoprostatectomy").build();
  }
}
J
cat > "${WORK}/good/good.yaml" <<'Y'
subject:
  code:
    id: "MONDO:0007947"
    label: "Marfan syndrome"
Y

# The #451 shape: valid identifier, unrelated concept.
cat > "${WORK}/bad/Bad.java" <<'J'
class Bad {
  void x() {
    OntologyClass a = ontologyClass("HP:0001250", "Seizure");
    OntologyClass b = ontologyClass("NCIT:C5189", "Radical Cystoprostatectomy");
  }
}
J

cat > "${WORK}/unresolved/Unres.java" <<'J'
class Unres {
  void x() {
    OntologyClass a = ontologyClass("HP:0001250", "Seizure");
    OntologyClass b = ontologyClass("NCIT:C99999999", "Entirely Fictional Procedure");
  }
}
J

cat > "${WORK}/empty/Empty.java" <<'J'
class Empty { void x() { int i = 1; } }
J

cat > "${WORK}/synonym/Syn.java" <<'J'
class Syn { void x() { OntologyClass a = ontologyClass("NCIT:C51899", "Cystoprostatectomy"); } }
J

cat > "${WORK}/unknownprefix/Unk.java" <<'J'
class Unk { void x() { OntologyClass a = ontologyClass("ZZZNOTANONTOLOGY:12345", "Some Label"); } }
J

# Exactly the four affected shapes named in issue #451.
cat > "${WORK}/451/UrothelialCarcinomaExample.java" <<'J'
class UrothelialCarcinomaExample {
  void biosample() {
    biosampleBuilder.setProcedure(Procedure.newBuilder().setCode(ontologyClass("NCIT:C5189", "Radical Cystoprostatectomy")).build());
  }
}
J
cat > "${WORK}/451/cancer-example.rst" <<'R'
.. code-block:: yaml

      procedure:
          code:
            id: "NCIT:C5189"
            label: "Radical Cystoprostatectomy"
R

# Offline resolution map: CURIE <TAB> label <TAB> synonym|synonym
MAP="${WORK}/map.tsv"
cat > "${MAP}" <<'M'
HP:Imag99	Zirli bloom
HP:0001250	Seizure	Seizures|Epileptic seizure
NCIT:C51899	Radical Cystoprostatectomy	Cystoprostatectomy|Radical Cystoprostatectomy
NCIT:C5189	Breast Extraskeletal Osteosarcoma	Breast Osteosarcoma
MONDO:0007947	Marfan syndrome	MFS
NCIT:C99999999	__NOTFOUND__
ENVO:00002006	liquid water
FOODON:03315426	yeast extract
SO:0001583	missense_variant
GO:0008150	biological_process
HP:0000006	Autosomal dominant inheritance	monoallelic_autosomal
OMIT:0032682	HP
NCIT:C48910	Subject
NCIT:C25683	Source
NCIT:C190111	Uberon
ECO:0000000	evidence
GO:0003674	molecular_function	F
GO:0016575	obsolete histone deacetylation		obsolete
GO:0006915	apoptotic process
M

# Report the tool path repo-relative: committed transcripts must carry no host paths.
REPO_ROOT="$(cd "${HERE}/../.." 2>/dev/null && pwd)"
TOOL_DISPLAY="${TOOL}"
case "${TOOL_DISPLAY}" in
  "${REPO_ROOT}"/*) TOOL_DISPLAY="${TOOL_DISPLAY#${REPO_ROOT}/}" ;;
  *)                TOOL_DISPLAY="$(basename "$(dirname "${TOOL}")")/$(basename "${TOOL}")" ;;
esac

echo "ontology-term-validate selftest"
echo "tool : ${TOOL_DISPLAY}"
echo ""
echo "── HERMETIC CASES (offline map, no network) ─────────────────────────────"

# 1 — known-good fixture passes
run_tool --offline-map "${MAP}" "${WORK}/good"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "VERDICT OK"; then
  ok "good fixture -> exit 0, VERDICT OK"
else bad "good fixture should exit 0 / VERDICT OK (got exit ${rc})" "${WORK}/out"; fi

# 2 — deliberately wrong CURIE FAILS (the tool bites)
run_tool --offline-map "${MAP}" "${WORK}/bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1"; then
  ok "wrong-CURIE fixture -> exit 1, mismatch=1"
else bad "wrong-CURIE fixture should exit 1 with mismatch=1 (got exit ${rc})" "${WORK}/out"; fi

# 3 — the actual #451 pair is reported MISMATCH with the true ontology label
run_tool --offline-map "${MAP}" "${WORK}/bad"; rc=$?
if has "${WORK}/out" "NCIT:C5189  written='Radical Cystoprostatectomy'  ontology='Breast Extraskeletal Osteosarcoma'"; then
  ok "#451 pair reported with both labels quoted"
else bad "#451 pair not reported with both labels" "${WORK}/out"; fi

# 4 — the corrected CURIE passes
run_tool --offline-map "${MAP}" "${WORK}/good"; rc=$?
if has "${WORK}/out" "mismatch=0"; then
  ok "NCIT:C51899 + 'Radical Cystoprostatectomy' -> no mismatch"
else bad "corrected CURIE should not mismatch" "${WORK}/out"; fi

# 5 — UNRESOLVED is not folded into OK
run_tool --offline-map "${MAP}" "${WORK}/unresolved"; rc=$?
if [ $rc -eq 4 ] && has "${WORK}/out" "unresolved=1" && has "${WORK}/out" "ok=1" \
   && has "${WORK}/out" "VERDICT CANNOT-DETERMINE" && has "${WORK}/out" "term-not-found-in-ols4"; then
  ok "nonexistent CURIE -> exit 4, unresolved=1, ok=1 (not folded)"
else bad "unresolved handling wrong (got exit ${rc}); want exit 4 unresolved=1 ok=1" "${WORK}/out"; fi

# 6 — empty scan is UNKNOWABLE, not clean
run_tool --offline-map "${MAP}" "${WORK}/empty"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "EMPTY SCAN" && hasnt "${WORK}/out" "VERDICT OK"; then
  ok "empty scan -> exit 3, EMPTY SCAN, never VERDICT OK"
else bad "empty scan should exit 3 with EMPTY SCAN (got exit ${rc})" "${WORK}/out"; fi

# 7 — fail-closed: no network means UNRESOLVED, never OK
run_tool --no-network "${WORK}/good"; rc=$?
if [ $rc -eq 4 ] && has "${WORK}/out" "network-disabled" && has "${WORK}/out" "ok=0"; then
  ok "--no-network -> exit 4, ok=0 (fail-closed)"
else bad "--no-network should exit 4 with ok=0 (got exit ${rc})" "${WORK}/out"; fi

# 8 — exact synonym is SYNONYM, not MISMATCH (false-positive control)
run_tool --offline-map "${MAP}" "${WORK}/synonym"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "synonym=1" && has "${WORK}/out" "mismatch=0"; then
  ok "exact synonym -> synonym=1, mismatch=0"
else bad "synonym should not be a mismatch (got exit ${rc})" "${WORK}/out"; fi

# 9 — unknown prefix is UNRESOLVED, not OK
run_tool --offline-map "${MAP}" "${WORK}/unknownprefix"; rc=$?
if [ $rc -eq 4 ] && has "${WORK}/out" "unknown-prefix:ZZZNOTANONTOLOGY" && has "${WORK}/out" "ok=0"; then
  ok "unknown prefix -> exit 4, unknown-prefix reason, ok=0"
else bad "unknown prefix should be UNRESOLVED (got exit ${rc})" "${WORK}/out"; fi

# 10 — --tolerate-unresolved downgrades the exit code but still PRINTS unresolved.
#      It forgives an unknown prefix; a term the service says does not exist is not forgiven.
run_tool --offline-map "${MAP}" --tolerate-unresolved "${WORK}/unknownprefix"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "unresolved=1" && has "${WORK}/out" "OK-WITH-UNRESOLVED"; then
  ok "--tolerate-unresolved -> exit 0 but unresolved=1 still reported"
else bad "--tolerate-unresolved behaviour wrong (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" --tolerate-unresolved "${WORK}/unresolved"; rc=$?
if [ $rc -eq 4 ] && has "${WORK}/out" "unresolved=1" && has "${WORK}/out" "VERDICT CANNOT-DETERMINE" && hasnt "${WORK}/out" "OK-WITH-UNRESOLVED"; then
  ok "--tolerate-unresolved does not forgive a term the service says does not exist -> exit 4"
else bad "--tolerate-unresolved forgave a missing term (got exit ${rc})" "${WORK}/out"; fi

# 10b — tolerance covers lookup failures only, even in a mixed scan.
cat > "${WORK}/unread.yaml" <<'Y'
id: HP:Imag99
label: >-
  Zirli drift
Y
run_tool --offline-map "${MAP}" --tolerate-unresolved "${WORK}/unread.yaml" "${WORK}/unresolved"; rc=$?
if [ $rc -eq 4 ] && has "${WORK}/out" "reason=value-not-read" && has "${WORK}/out" "unresolved=2 " \
   && has "${WORK}/out" "VERDICT CANNOT-DETERMINE"; then
  ok "tolerance keeps exit 4 for an unread value alongside a missing term"
else bad "tolerance excused an unread value (exit ${rc})" "${WORK}/out"; fi

# 11 — both #451 surfaces (Java + RST yaml block) are detected
run_tool --offline-map "${MAP}" "${WORK}/451"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "UrothelialCarcinomaExample.java" && has "${WORK}/out" "cancer-example.rst"; then
  ok "#451 detected in BOTH the Java and the RST/YAML surface"
else bad "#451 should be found in both Java and RST (got exit ${rc})" "${WORK}/out"; fi

# 12 — a bad --timeout is a USAGE error (exit 2), never exit 1 (= MISMATCH)
for t in abc -5 0; do
  run_tool --offline-map "${MAP}" --timeout "$t" "${WORK}/good"; rc=$?
  if [ $rc -eq 2 ] && has "${WORK}/out" "--timeout must be a positive number" && hasnt "${WORK}/out" "VERDICT"; then
    ok "--timeout '$t' -> exit 2 usage error, no VERDICT"
  else bad "--timeout '$t' should exit 2 with a usage message (got exit ${rc})" "${WORK}/out"; fi
done
run_tool --offline-map "${MAP}" --timeout 2.5 "${WORK}/good"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "VERDICT OK"; then
  ok "--timeout 2.5 accepted (control: validation is not over-strict)"
else bad "--timeout 2.5 should be accepted (got exit ${rc})" "${WORK}/out"; fi

# 13 — an unwritable --json path fails cleanly (exit 2) and NO VERDICT is printed.
#      It used to print "VERDICT OK — exit 0", then throw, then exit 1.
for fx in good empty; do
  run_tool --offline-map "${MAP}" --json "${WORK}/no-such-dir/report.json" "${WORK}/${fx}"; rc=$?
  if [ $rc -eq 2 ] && has "${WORK}/out" "cannot write --json file" && hasnt "${WORK}/out" "VERDICT" \
     && hasnt "${WORK}/out" "Traceback"; then
    ok "--json <unwritable> on ${fx} fixture -> exit 2, no VERDICT line, no traceback"
  else bad "--json <unwritable> on ${fx} fixture should exit 2 with no VERDICT (got exit ${rc})" "${WORK}/out"; fi
done
rm -f "${WORK}/report.json"
run_tool --offline-map "${MAP}" --json "${WORK}/report.json" "${WORK}/good"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "VERDICT OK" && has "${WORK}/report.json" '"verdict": "OK"' \
   && has "${WORK}/report.json" '"exit": 0'; then
  ok "--json <writable> -> exit 0, report written and agrees with VERDICT (control)"
else bad "--json <writable> should write a report agreeing with exit 0 (got exit ${rc})" "${WORK}/out"; fi

# ── Rust ─────────────────────────────────────────────────────────────────────
# Shapes taken from real Rust phenopacket tooling, not invented. Every negative
# below is a pair the extractor must NOT make, written so that making it would
# change the verdict -- a control that cannot fail is not a control.
mkdir -p "${WORK}/rs_good" "${WORK}/rs_labelfirst" "${WORK}/rs_field" "${WORK}/rs_ambig_ok" \
         "${WORK}/rs_ambig_bad" "${WORK}/rs_accession" "${WORK}/rs_boundary"

cat > "${WORK}/rs_good/good.rs" <<'R'
fn fixtures() {
    let a = HpoTermData::from_str("HP:0001250", "Seizure", "observed").unwrap();
    let b = HpoTermDuplet::new("Marfan syndrome","MONDO:0007947" );
    // The .expect() text is NOT an argument next to the identifier. If it were
    // paired, this line alone would turn the verdict to MISMATCH.
    let c = find(&children, "NCIT:C51899").expect("Breast Extraskeletal Osteosarcoma");
    let d = vec![("NCIT:C51899", "Radical Cystoprostatectomy"),
        ("HP:0001250", "Seizure")];
    let e = Moi { hpo_id: "HP:0001250".to_string(), hpo_label: "Seizure".to_string() };
    let f = DiseaseData {
        disease_id: "MONDO:0007947".to_string(),
        disease_label: "Marfan syndrome".to_string(),
    };
    let g = HpoTermDuplet::new(
        "Seizure",
        "HP:0001250",
    );
}
R
cat > "${WORK}/rs_labelfirst/bad.rs" <<'R'
fn f() { let d = HpoTermDuplet::new("Radical Cystoprostatectomy", "NCIT:C5189"); }
R
cat > "${WORK}/rs_field/bad.rs" <<'R'
fn f() -> OntologyClass {
    OntologyClass {
        id: "NCIT:C5189".to_string(),
        label: "Radical Cystoprostatectomy".to_string(),
    }
}
R
cat > "${WORK}/rs_ambig_ok/a.rs" <<'R'
fn f() { let x = row("Seizure", "HP:0001250", "observed"); }
R
cat > "${WORK}/rs_ambig_bad/a.rs" <<'R'
fn f() { let x = row("Marfan syndrome", "HP:0001250", "observed"); }
R
cat > "${WORK}/rs_accession/a.rs" <<'R'
fn f() { let v = VariantDto::hgvs_c("c.8242G>T", "NM_000138.5"); }
R
cat > "${WORK}/rs_boundary/a.rs" <<'R'
fn f() { let v = vec![
        ("Marfan syndrome", "HP:0001250"),
        ("Seizure", "MONDO:0007947")]; }
R

echo ""
echo "── RUST CASES (offline map) ─────────────────────────────────────────────"

# R1 — every Rust shape is read, and the .expect() decoy is not paired
run_tool --offline-map "${MAP}" "${WORK}/rs_good"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "pairs=3" && has "${WORK}/out" "mismatch=0"; then
  ok "rust: all shapes read (3 distinct pairs), .expect() text not paired -> exit 0"
else bad "rust good fixture should exit 0 with pairs=3 (got exit ${rc})" "${WORK}/out"; fi

# R2 — label-first argument order: the planted #451 pair is caught
run_tool --offline-map "${MAP}" "${WORK}/rs_labelfirst"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "NCIT:C5189  written='Radical Cystoprostatectomy'  ontology='Breast Extraskeletal Osteosarcoma'"; then
  ok "rust: label-first arguments, planted mismatch -> exit 1"
else bad "rust label-first mismatch should exit 1 (got exit ${rc})" "${WORK}/out"; fi

# R3 — struct fields: id / label across lines, planted mismatch, with its line
run_tool --offline-map "${MAP}" "${WORK}/rs_field"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "at bad.rs:3"; then
  ok "rust: struct fields, planted mismatch -> exit 1 at the id line"
else bad "rust struct-field mismatch should exit 1 at bad.rs:3 (got exit ${rc})" "${WORK}/out"; fi

# R4 — a label on both sides: passes when EITHER is the term's label
run_tool --offline-map "${MAP}" "${WORK}/rs_ambig_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1" && has "${WORK}/out" "mismatch=0"; then
  ok "rust: label on both sides, preceding one is right -> OK, not a false MISMATCH"
else bad "rust ambiguous-order pair should pass on the preceding label (got exit ${rc})" "${WORK}/out"; fi

# R5 — ...and still bites when NEITHER is
run_tool --offline-map "${MAP}" "${WORK}/rs_ambig_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1"; then
  ok "rust: label on both sides, neither is right -> MISMATCH (exit 1)"
else bad "rust ambiguous-order pair with no right label should exit 1 (got exit ${rc})" "${WORK}/out"; fi

# R6 — a transcript accession is not an identifier: nothing to check, exit 3
run_tool --offline-map "${MAP}" "${WORK}/rs_accession"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "EMPTY SCAN"; then
  ok "rust: NM_ accession is not read as an identifier -> exit 3, EMPTY SCAN"
else bad "rust accession-only file should be an empty scan (got exit ${rc})" "${WORK}/out"; fi

# R7 — a label is never borrowed from the neighbouring tuple. Borrowing would
#      pair each identifier with the OTHER tuple's label, which happens to be
#      correct, and report clean.
run_tool --offline-map "${MAP}" "${WORK}/rs_boundary"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=2"; then
  ok "rust: tuple boundary respected -> both swapped labels reported (mismatch=2)"
else bad "rust tuple-boundary fixture should report mismatch=2 (got exit ${rc})" "${WORK}/out"; fi

# R8-R11 -- from the independent review of the first Rust extractor. R8 and R9
# are its two reproductions of a real mismatch reported clean; both were exit 0
# before the fix. R10 and R11 are controls that the fix is not simply stricter.
mkdir -p "${WORK}/rs_m1_shared" "${WORK}/rs_m1_table" "${WORK}/rs_table_labelfirst" "${WORK}/rs_sibling"
cat > "${WORK}/rs_m1_shared/a.rs" <<'R'
fn f() {
    let a = row("Seizure", "HP:0001250", "Marfan syndrome");
}
fn g() {
    let b = pair("HP:0001250", "Marfan syndrome");
}
R
cat > "${WORK}/rs_m1_table/a.rs" <<'R'
const TERMS: [&str; 4] = ["HP:0001250", "Seizure", "HP:0001250", "Marfan syndrome"];
R
cat > "${WORK}/rs_table_labelfirst/a.rs" <<'R'
const TERMS: [&str; 4] = ["Seizure", "HP:0001250", "Marfan syndrome", "MONDO:0007947"];
R
cat > "${WORK}/rs_sibling/a.rs" <<'R'
fn f() -> Vec<T> {
    vec![
        T { id: "MONDO:0007947", label: "Marfan syndrome" },
        T { id: "HP:0001250", name: "x" },
    ]
}
R

# R8 — an ambiguous call must not excuse an unambiguous mismatch in the same file
run_tool --offline-map "${MAP}" "${WORK}/rs_m1_shared"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "ok=1" && has "${WORK}/out" "at a.rs:5"; then
  ok "rust: ambiguity is per occurrence -> the plain mismatch at line 5 is still reported"
else bad "rust: one ambiguous call excused a real mismatch elsewhere (got exit ${rc})" "${WORK}/out"; fi

# R9 — a flat identifier-first table: a copy-pasted identifier is caught
run_tool --offline-map "${MAP}" "${WORK}/rs_m1_table"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "written='Marfan syndrome'"; then
  ok "rust: flat identifier-first table, repeated identifier -> MISMATCH (exit 1)"
else bad "rust: flat table with a repeated identifier should exit 1 (got exit ${rc})" "${WORK}/out"; fi

# R10 — control: the same table written label-first is entirely correct
run_tool --offline-map "${MAP}" "${WORK}/rs_table_labelfirst"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=2" && has "${WORK}/out" "pairs=2"; then
  ok "rust: flat label-first table -> both pairs read and OK (control)"
else bad "rust: flat label-first table should be ok=2 pairs=2 (got exit ${rc})" "${WORK}/out"; fi

# R11 — a struct with no label does not borrow its sibling's
run_tool --offline-map "${MAP}" "${WORK}/rs_sibling"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "pairs=1" && has "${WORK}/out" "mismatch=0"; then
  ok "rust: sibling struct's label is not borrowed -> pairs=1, no false MISMATCH"
else bad "rust: a label was borrowed from a sibling struct (got exit ${rc})" "${WORK}/out"; fi

# R12-R14 -- from the second review. R12 is a false OK that the R11 fix itself
# introduced; R13 is its control; R14 makes a silent skip visible.
mkdir -p "${WORK}/rs_nested_bad" "${WORK}/rs_nested_ok" "${WORK}/rs_trailing"
cat > "${WORK}/rs_nested_bad/a.rs" <<'R'
fn f() -> Term {
    Term {
        id: "HP:0001250",
        parent: Ref { id: "MONDO:0007947" },
        label: "Marfan syndrome",
    }
}
R
cat > "${WORK}/rs_nested_ok/a.rs" <<'R'
fn f() -> Term {
    Term {
        id: "HP:0001250",
        parent: Ref { id: "MONDO:0007947" },
        label: "Seizure",
    }
}
R
cat > "${WORK}/rs_trailing/a.rs" <<'R'
fn f() { let x = alias("HP:0001250", "Seizure", "MONDO:0007947"); }
R

# R12 — a nested inline id neither stops the outer scan nor takes the outer label
run_tool --offline-map "${MAP}" "${WORK}/rs_nested_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "HP:0001250  written='Marfan syndrome'  ontology='Seizure'" && has "${WORK}/out" "pairs=1"; then
  ok "rust: nested inline struct between id and label -> the outer mismatch is reported"
else bad "rust: a nested inline id hid the outer mismatch (got exit ${rc})" "${WORK}/out"; fi

# R13 — control: with the right outer label the same shape is one clean pair
run_tool --offline-map "${MAP}" "${WORK}/rs_nested_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1" && has "${WORK}/out" "pairs=1"; then
  ok "rust: nested inline struct, outer label right -> ok=1 pairs=1 (control)"
else bad "rust: nested inline struct with a right label should be ok=1 pairs=1 (got exit ${rc})" "${WORK}/out"; fi

# R14 — an identifier left without a label is counted out loud, never just dropped
run_tool --offline-map "${MAP}" "${WORK}/rs_trailing"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "unlabelled ids : 1 distinct Rust identifier with no label beside it"; then
  ok "rust: trailing identifier with no label -> reported as unlabelled, not silently skipped"
else bad "rust: an unpaired identifier should be counted in the header (got exit ${rc})" "${WORK}/out"; fi

# ── Rust LEXER cases ──────────────────────────────────────────────
# One group per string form the reader must know. Each group has a BAD fixture
# (a wrong pair the tool must report) and, where it matters, a control (the
# same shape written right, which must read clean) so a lexer that simply stopped
# finding pairs cannot pass. Every fixture is a shape the old per-line pattern
# lost or misread; the old tool was run against this block to confirm that.
rs_fx() { mkdir -p "${WORK}/$1"; cat > "${WORK}/$1/a.rs"; }

rs_fx lx_raw_bad <<'R'
fn f() {
    let a = pair(r#"HP:0001250"#, r"Marfan syndrome");
    let b = pair(r##"MONDO:0007947"##, r#"Seizure"#);
}
R
rs_fx lx_raw_ok <<'R'
fn f() {
    let a = pair(r#"HP:0001250"#, r"Seizure");
    let b = pair(r##"Marfan syndrome"##, r#"MONDO:0007947"#);
}
R
rs_fx lx_afterraw_bad <<'R'
fn f() { let n = r#"ends in a space "#; let t = pair("HP:0001250", "Marfan syndrome"); }
R
rs_fx lx_afterraw_ok <<'R'
fn f() { let n = r#"ends in a space "#; let t = pair("HP:0001250", "Seizure"); }
R
rs_fx lx_char_bad <<'R'
fn f<'a>(x: &'a str) { let q = '"'; let e = '\''; let t = pair("HP:0001250", "Marfan syndrome"); }
R
rs_fx lx_char_ok <<'R'
fn f<'a>(x: &'a str) { let q = '"'; let e = '\''; let t = pair("HP:0001250", "Seizure"); }
R
rs_fx lx_bchar <<'R'
fn f() { let b = b'"'; let t = pair("HP:0001250", "Marfan syndrome"); }
R
rs_fx lx_multi_bad <<'R'
fn f() {
    let s = "first line
second line.", pair("HP:0001250", "Marfan syndrome");
}
R
rs_fx lx_multi_ok <<'R'
fn f() {
    let s = "first line
second line.", pair("HP:0001250", "Seizure");
}
R
rs_fx lx_cont_bad <<'R'
fn f() { let t = pair("HP:0001250", "Marfan \
        syndrome"); }
R
rs_fx lx_cont_ok <<'R'
fn f() { let t = pair("HP:0001250", "Seiz\
        ure"); }
R
rs_fx lx_blockc_bad <<'R'
fn f() { let t = pair("HP:0001250", /* the term */ "Marfan syndrome"); }
R
rs_fx lx_blockc_ok <<'R'
fn f() { let t = pair("HP:0001250", /* the term */ "Seizure"); }
R
rs_fx lx_blockc_str <<'R'
fn f() { let t = pair("HP:0001250", /* "Seizure" was here */ "Marfan syndrome"); }
R
rs_fx lx_linec_bad <<'R'
fn f() {
    let t = pair("HP:0001250", // the label
        "Marfan syndrome");
}
R
rs_fx lx_incomment <<'R'
// old: pair("HP:0001250", "Marfan syndrome")
fn f() {}
R
rs_fx lx_nested <<'R'
/* outer /* inner */ still "unbalanced */ fn f() { let t = pair("HP:0001250", "Marfan syndrome"); }
R
rs_fx lx_bytes <<'R'
fn f() { let t = pair(b"HP:0001250", "Marfan syndrome"); }
R
rs_fx lx_bytes_ok <<'R'
fn f() { let k = b"skip me"; let t = pair("HP:0001250", "Seizure"); let u = br#"HP:0001250"#; }
R
rs_fx lx_json <<'R'
fn f() { let j = r#"{"hpoId": "HP:0001250", "note": "Marfan syndrome"}"#; }
R
# A red control from review: a wrong pair inside a raw blob, the SAME identifier paired
# correctly in another file. Per-distinct-id counting hid this one.
mkdir -p "${WORK}/lx_rawdup"
cat > "${WORK}/lx_rawdup/a.rs" <<'R'
fn a() { let t = r#"{
  "terms": ["HP:0001250", "Marfan syndrome"]
}"#; }
fn b() { let u = r#"["HP:0001250", "Thick eyebrow"]"#; }
R
cat > "${WORK}/lx_rawdup/b.rs" <<'R'
fn c() { f("HP:0001250", "Seizure"); }
R
mkdir -p "${WORK}/lx_rawdup_ok"
cat > "${WORK}/lx_rawdup_ok/a.rs" <<'R'
fn a() { let t = r#"{
  "terms": ["HP:0001250", "Seizure"]
}"#; }
R
cat > "${WORK}/lx_rawdup_ok/b.rs" <<'R'
fn c() { f("HP:0001250", "Seizure"); }
R
# From review: the JSON OBJECT form, id paired right in another file.
mkdir -p "${WORK}/lx_jsonobj" "${WORK}/lx_jsonobj_ok"
cat > "${WORK}/lx_jsonobj/a.rs" <<'R'
fn a() { let t = r#"{"id": "HP:0001250", "label": "Thick eyebrow"}"#; }
fn b() { let u = r#"{
  "label": "Marfan syndrome",
  "id": "HP:0001250"
}"#; }
R
cat > "${WORK}/lx_jsonobj/b.rs" <<'R'
fn c() { f("HP:0001250", "Seizure"); }
R
cat > "${WORK}/lx_jsonobj_ok/a.rs" <<'R'
fn a() { let t = r#"{"id": "HP:0001250", "label": "Seizure", "note": "Marfan syndrome"}"#; }
R
cat > "${WORK}/lx_jsonobj_ok/b.rs" <<'R'
fn c() { f("HP:0001250", "Seizure"); }
R
rs_fx lx_unicode <<'R'
fn f() { let é = 1; /* über naïve */ let t = pair("HP:0001250", "Marfan syndrome"); }
R
rs_fx lx_lostsync <<'R'
fn a() { pair("HP:0001250", "Marfan syndrome"); }
fn b() { let q = "oops; }
R

echo ""
echo "── RUST LEXER CASES (offline map) ───────────────────────────────────────"

# L1 -- raw strings are strings: both the identifier and the label can be one
run_tool --offline-map "${MAP}" "${WORK}/lx_raw_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=2" && has "${WORK}/out" "written='Marfan syndrome'"; then
  ok "lexer: raw r\"..\", r#\"..\"#, r##\"..\"## read as identifier and label -> wrong pairs reported"
else bad "lexer: raw-string wrong pairs should be mismatch=2 (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_raw_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=2" && has "${WORK}/out" "pairs=2"; then
  ok "lexer: raw strings, right labels, either order -> ok=2 pairs=2 (control)"
else bad "lexer: raw-string right pairs should be ok=2 pairs=2 (got exit ${rc})" "${WORK}/out"; fi

# L1b -- a WRONG pair on the same line, right after a raw string full of quotes
run_tool --offline-map "${MAP}" "${WORK}/lx_afterraw_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "at a.rs:1"; then
  ok "lexer: wrong pair after a raw string on the same line -> reported (exit 1)"
else bad "lexer: a raw string's quotes hid a wrong pair on its line (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_afterraw_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1" && has "${WORK}/out" "pairs=1"; then
  ok "lexer: right pair after a raw string on the same line -> ok=1 (control)"
else bad "lexer: right pair after a raw string should be ok=1 pairs=1 (got exit ${rc})" "${WORK}/out"; fi

# L2 -- char literals and lifetimes do not open or close a string
run_tool --offline-map "${MAP}" "${WORK}/lx_char_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "at a.rs:1"; then
  ok "lexer: '\"' '\\'' b'\"' and a lifetime before a wrong pair -> reported (exit 1)"
else bad "lexer: char literals desynced the reader (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_char_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1" && has "${WORK}/out" "pairs=1"; then
  ok "lexer: same line with the right label -> ok=1 pairs=1 (control)"
else bad "lexer: char-literal control should be ok=1 pairs=1 (got exit ${rc})" "${WORK}/out"; fi

run_tool --offline-map "${MAP}" "${WORK}/lx_bchar"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "at a.rs:1"; then
  ok "lexer: byte char literal b'\"' before a wrong pair -> reported (exit 1)"
else bad "lexer: b'\"' desynced the reader (got exit ${rc})" "${WORK}/out"; fi

# L3 -- a multi-line string is one string; the pair on its closing line is found
run_tool --offline-map "${MAP}" "${WORK}/lx_multi_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "at a.rs:3"; then
  ok "lexer: wrong pair on the closing line of a multi-line string -> reported at line 3"
else bad "lexer: multi-line string hid the pair on its closing line (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_multi_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1" && has "${WORK}/out" "pairs=1"; then
  ok "lexer: multi-line string, right label on the closing line -> ok=1 (control)"
else bad "lexer: multi-line control should be ok=1 pairs=1 (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_cont_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "written='Marfan syndrome'"; then
  ok "lexer: label continued with a trailing backslash is one label -> wrong one reported"
else bad "lexer: a backslash-continued label was not read (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_cont_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1" && has "${WORK}/out" "pairs=1"; then
  ok "lexer: 'Seiz\\<newline>   ure' joins to 'Seizure' -> ok=1 (control)"
else bad "lexer: continuation should join to Seizure (got exit ${rc})" "${WORK}/out"; fi

# L4 -- comments
run_tool --offline-map "${MAP}" "${WORK}/lx_blockc_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "written='Marfan syndrome'"; then
  ok "lexer: block comment between two arguments does not stop them pairing -> wrong pair reported"
else bad "lexer: a block comment between arguments broke the pairing (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_blockc_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1" && has "${WORK}/out" "pairs=1"; then
  ok "lexer: block comment between arguments, right label -> ok=1 (control)"
else bad "lexer: block-comment control should be ok=1 pairs=1 (got exit ${rc})" "${WORK}/out"; fi
# The string INSIDE the comment must not become the label: if it did, HP:0001250
# would take "Seizure" and this wrong pair would read clean.
run_tool --offline-map "${MAP}" "${WORK}/lx_blockc_str"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "written='Marfan syndrome'"; then
  ok "lexer: a string inside a comment between arguments is not borrowed as the label"
else bad "lexer: a commented-out label excused a wrong pair (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_linec_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "at a.rs:2"; then
  ok "lexer: line comment between arguments across a newline -> still paired (exit 1)"
else bad "lexer: a line comment between arguments broke the pairing (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_incomment"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "at a.rs:1"; then
  ok "lexer: code inside a comment is still read (as the other extractors do)"
else bad "lexer: a pair inside a comment should still be read (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_nested"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1"; then
  ok "lexer: nested block comment, unbalanced quote inside it -> the pair after it is found"
else bad "lexer: a nested block comment desynced the reader (got exit ${rc})" "${WORK}/out"; fi

# L5 -- byte strings are skipped, not misread
run_tool --offline-map "${MAP}" "${WORK}/lx_bytes"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "EMPTY SCAN"; then
  ok "lexer: b\"HP:..\" is bytes, not an identifier -> nothing paired (exit 3, EMPTY SCAN)"
else bad "lexer: a byte string was read as text (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_bytes_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1" && has "${WORK}/out" "pairs=1" && hasnt "${WORK}/out" "lexer warnings"; then
  ok "lexer: byte and raw-byte strings around a real pair are skipped, pair read (control)"
else bad "lexer: byte-string control should be ok=1 pairs=1 (got exit ${rc})" "${WORK}/out"; fi

# L6 -- JSON inside a raw string is not paired by accident, and not forgotten
run_tool --offline-map "${MAP}" "${WORK}/lx_json"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "EMPTY SCAN" && has "${WORK}/out" "unlabelled ids : 1 distinct"; then
  ok "lexer: identifier inside a raw JSON blob is not paired with a JSON key, and is counted unchecked"
else bad "lexer: raw JSON blob should be unpaired but counted (got exit ${rc})" "${WORK}/out"; fi

# L6b -- review finding (high): wrong pair in a raw blob, identifier also paired elsewhere
run_tool --offline-map "${MAP}" "${WORK}/lx_rawdup"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=2" && has "${WORK}/out" "at a.rs:2" && has "${WORK}/out" "at a.rs:4"; then
  ok "lexer: wrong pair inside a raw string is reported even when the id is paired elsewhere (exit 1)"
else bad "lexer: raw-string wrong pair hidden by a correct pair elsewhere (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_rawdup_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=2" && has "${WORK}/out" "mismatch=0"; then
  ok "lexer: right pair inside a raw string + right pair elsewhere -> ok=2 (control)"
else bad "lexer: right raw-string pair should be ok (got exit ${rc})" "${WORK}/out"; fi

# L6c -- from review: wrong pair in a JSON OBJECT in a raw string, id also paired elsewhere
run_tool --offline-map "${MAP}" "${WORK}/lx_jsonobj"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "'Thick eyebrow'" && has "${WORK}/out" "'Marfan syndrome'"; then
  ok "lexer: wrong pair in a JSON object in a raw string is reported, either key order (exit 1)"
else bad "lexer: JSON-object wrong pair hidden by a correct pair elsewhere (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_jsonobj_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "mismatch=0" && hasnt "${WORK}/out" "Marfan"; then
  ok "lexer: right JSON-object pair; an unrelated 'note' value is not taken for a label (control)"
else bad "lexer: right JSON-object pair should be clean (got exit ${rc})" "${WORK}/out"; fi

# From review: a raw blob inside a COMMENT, id paired right elsewhere
mkdir -p "${WORK}/lx_cblob" "${WORK}/lx_cblob2"
cat > "${WORK}/lx_cblob/a.rs" <<'R'
// let t = r#"["HP:0001250", "Thick eyebrow"]"#;
fn a() {}
R
cat > "${WORK}/lx_cblob2/a.rs" <<'R'
/* old: let t = r#"["HP:0001250", "Thick eyebrow"]"#; */
fn a() {}
R
for d in lx_cblob lx_cblob2; do cp "${WORK}/lx_rawdup_ok/b.rs" "${WORK}/${d}/b.rs"; done
for d in lx_cblob lx_cblob2; do
  run_tool --offline-map "${MAP}" "${WORK}/${d}"; rc=$?
  if [ $rc -eq 1 ] && has "${WORK}/out" "'Thick eyebrow'"; then
    ok "lexer: wrong pair in a raw blob inside a comment is reported, id paired elsewhere (${d})"
  else bad "lexer: commented-out raw blob hid a wrong pair (${d}, got exit ${rc})" "${WORK}/out"; fi
done

# finding 2: shapes the reader does not pair must still be COUNTED, per occurrence
mkdir -p "${WORK}/lx_occ" "${WORK}/lx_occ2"
cat > "${WORK}/lx_occ/a.rs" <<'R'
fn a() { let t = r#"{"id": "HP:0001250", "excluded": false, "label": "Thick eyebrow"}"#; }
R
cat > "${WORK}/lx_occ2/a.rs" <<'R'
fn a() { let t = r#"{"id": "HP:0001250", "prefLabel": "Thick eyebrow"}"#; }
R
for d in lx_occ lx_occ2; do cp "${WORK}/lx_rawdup_ok/b.rs" "${WORK}/${d}/b.rs"; done
run_tool --offline-map "${MAP}" "${WORK}/lx_occ"; rc=$?
if has "${WORK}/out" "unlabelled ids : 1 distinct"; then
  ok "lexer: an id in a shape the reader does not pair is counted unchecked though paired elsewhere"
else bad "lexer: unpaired occurrence vanished because the id is paired elsewhere (exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/lx_occ2"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "'Thick eyebrow'"; then
  ok "lexer: a key ending in 'label' (prefLabel) is read as the label (exit 1)"
else bad "lexer: prefLabel pair not read (exit ${rc})" "${WORK}/out"; fi

# From a second review: a quote before an id that is NOT a token must not hide it
mkdir -p "${WORK}/lx_qid" "${WORK}/lx_qid2"
cat > "${WORK}/lx_qid/a.rs" <<'R'
fn a() { let t = r#"{"HP:0001250": "Thick eyebrow"}"#; }
R
cat > "${WORK}/lx_qid2/a.rs" <<'R'
fn a() { let t = r#"{\"id\":\"HP:0001250\",\"label\":\"Thick eyebrow\"}"#; }
R
for d in lx_qid lx_qid2; do
  cp "${WORK}/lx_rawdup_ok/b.rs" "${WORK}/${d}/b.rs"
  run_tool --offline-map "${MAP}" "${WORK}/${d}"
  if has "${WORK}/out" "unlabelled ids : 1 distinct"; then
    ok "lexer: a quoted id that is not a token still counts as unchecked, paired elsewhere (${d})"
  else bad "lexer: quoted non-token id vanished from the count (${d})" "${WORK}/out"; fi
done

# Round 4: an id at the START of a longer quoted string. And the ACCOUNTING RULE
# as a test: over every raw-string case, occurrences == paired + unchecked, the
# occurrence total equals what grep finds in the fixture, and the unchecked total
# equals the number the header prints. A dropped occurrence fails whatever its shape.
mkdir -p "${WORK}/lx_longstr" "${WORK}/lx_longstr2"
cat > "${WORK}/lx_longstr/a.rs" <<'R'
fn a() { let t = r#"["HP:0001250 Thick eyebrow"]"#; }
R
cat > "${WORK}/lx_longstr2/a.rs" <<'R'
fn a() { let t = r#"{"text": "HP:0001250 - Thick eyebrow"}"#; }
R
for d in lx_longstr lx_longstr2; do cp "${WORK}/lx_rawdup_ok/b.rs" "${WORK}/${d}/b.rs"; done
for d in lx_longstr lx_longstr2; do
  run_tool --offline-map "${MAP}" "${WORK}/${d}"
  if has "${WORK}/out" "unlabelled ids : 1 distinct"; then
    ok "lexer: an id at the start of a longer quoted string is counted unchecked (${d})"
  else bad "lexer: id at the start of a longer string vanished (${d})" "${WORK}/out"; fi
done
# Round 5: raw BYTE and raw C strings, and every counted shape from the review.
# Each fixture holds ONLY raw-string ids, so a grep over a.rs is the truth.
accfx() { mkdir -p "${WORK}/$1"; cat > "${WORK}/$1/a.rs"; }
accfx lx_br <<'R'
fn a() { let t = br#"HP:0001250"#; }
R
accfx lx_cr <<'R'
fn a() { let t = cr#"{"id": "HP:0001250", "label": "Thick eyebrow"}"#; }
R
accfx lx_brcr2 <<'R'
fn a() { let t = br##"["HP:0001250", "MONDO:0007947"]"##; let u = cr"HP:0001250"; }
R
accfx lx_glued_after <<'R'
fn a() { let t = r#"HP:0001250abc"#; }
R
accfx lx_url <<'R'
fn a() { let t = r#"http://purl.example.org/obo/HP:0001250"#; }
R
accfx lx_four <<'R'
fn a() { let t = r#"HP:0001250 HP:0001250 MONDO:0007947 MONDO:0007947"#; }
R
accfx lx_trail <<'R'
fn a() { let t = r#"HP:0001250. HP:0001250- MONDO:0007947."#; }
R
accfx lx_taxon <<'R'
fn a() { let t = r#"["NCBITaxon:9606", "SCTID:12345"]"#; }
R
accfx lx_accent <<'R'
fn a() { let t = r#"ÉHP:0001250É"#; }
R
for d in lx_br lx_cr lx_brcr2 lx_glued_after lx_url lx_four lx_trail lx_taxon lx_accent; do
  cp "${WORK}/lx_rawdup_ok/b.rs" "${WORK}/${d}/b.rs"
done
ACC_BAD=0; ACC_N=0
for d in lx_raw_bad lx_raw_ok lx_json lx_rawdup lx_rawdup_ok lx_jsonobj lx_jsonobj_ok lx_cblob lx_cblob2 \
         lx_occ lx_occ2 lx_qid lx_qid2 lx_longstr lx_longstr2 \
         lx_br lx_cr lx_brcr2 lx_glued_after lx_url lx_four lx_trail lx_taxon lx_accent; do
  ACC_N=$((ACC_N+1))
  "${TOOL}" --offline-map "${MAP}" --json "${WORK}/acc.json" "${WORK}/${d}" > "${WORK}/out" 2>&1
  # The truth is a plain search of every file in the case, made by grep and not by the tool.
  truth=$(cat "${WORK}/${d}"/*.rs | grep -o -E 'HP:[0-9]{7}|MONDO:[0-9]{7}|NCBITaxon:9606|SCTID:12345' | wc -l | tr -d ' ')
  verdict=$(python3 - "${WORK}/acc.json" "${WORK}/out" "${truth}" <<'PYE'
import json, re, sys
j = json.load(open(sys.argv[1]))["rust_ids"]
out = open(sys.argv[2]).read()
truth = int(sys.argv[3])
m = re.search(r"unlabelled ids : (\d+) distinct.*?(?:\[(\d+) occurrences\])?\n", out)
hdr = (int(m.group(2)) if m and m.group(2) else int(m.group(1))) if m else 0
ok = (j["occurrences"] == truth and j["paired"] + j["unchecked"] == j["occurrences"]
      and j["unchecked"] == hdr)
print("OK" if ok else "BAD occ=%s paired=%s unchecked=%s truth=%s header=%s" % (j["occurrences"], j["paired"], j["unchecked"], truth, hdr))
PYE
)
  [ "${verdict}" = "OK" ] || { ACC_BAD=$((ACC_BAD+1)); printf '        accounting %s: %s\n' "${d}" "${verdict}"; }
done
# WHOLE-FILE ACCOUNTING (after five review rounds on one class of fault). Shapes
# that used to be dropped without a word are now each counted, because the count
# is a search of the text and no longer a question asked shape by shape. Each case
# states how many occurrences it holds; the one shape that still cannot be seen
# (an identifier split across two lines) is pinned at 0 so the limit is a tested fact.
accfx lx_w_underscore <<'R'
fn a() { let t = r#"HP_0001250 http://purl.obolibrary.org/obo/HP_0001250"#; }
R
accfx lx_w_glued_us <<'R'
fn a() { let t = r#"term_HP:0001250"#; }
R
accfx lx_w_glued_alnum <<'R'
fn a() { let t = r#"9HP:0001250 XHP:0001250"#; }
R
accfx lx_w_split <<'R'
fn a() { let t = r#"HP:
0001250"#; }
R
accfx lx_w_plain_mid <<'R'
fn a() { let t = "see HP:0001250 here"; let u = "HP:0001250 Thick eyebrow"; }
R
accfx lx_w_bytes <<'R'
fn a() { let t = b"HP:0001250"; let u = c"HP:0001250 x"; }
R
accfx lx_w_comment <<'R'
// HP:0001250 is mentioned here, and again: HP:0001250
/* and MONDO:0007947 in a block /* nested HP:0001250 */ */
fn a() {}
R
accfx lx_w_transcript <<'R'
fn a() { let t = "NM_000138.5 and ENST_0001 are not ontology terms"; }
R
accfx lx_w_code <<'R'
struct S { hp: u8 } fn a() -> S { S { hp:1 } }
R
W_BAD=0
wcase() { # <dir> <occurrences> <unchecked>
  "${TOOL}" --offline-map "${MAP}" --json "${WORK}/w.json" "${WORK}/$1" > "${WORK}/out" 2>&1
  python3 - "${WORK}/w.json" "$2" "$3" <<'PYE' || { W_BAD=$((W_BAD+1)); printf '        whole-file accounting %s: wanted occurrences=%s unchecked=%s\n' "$1" "$2" "$3"; }
import json, sys
j = json.load(open(sys.argv[1]))["rust_ids"]
sys.exit(0 if (j["occurrences"], j["unchecked"], j["paired"]) == (int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[2]) - int(sys.argv[3])) else 1)
PYE
}
wcase lx_w_underscore 2 2      # underscore spelling and the PURL tail
wcase lx_w_glued_us 1 1        # an underscore before the prefix does not hide it
wcase lx_w_glued_alnum 0 0     # a letter or digit before it makes it part of a longer word
wcase lx_w_split 0 0           # the one stated blind spot
wcase lx_w_plain_mid 2 2       # mid-string and start-of-string, in PLAIN strings
wcase lx_w_bytes 2 2           # plain byte and C strings
wcase lx_w_comment 4 4         # bare identifiers in line and nested block comments
wcase lx_w_transcript 0 0      # an underscore accession with an unknown prefix is not a term
wcase lx_w_code 0 0            # `hp:1` in code, outside any string or comment, is not text
# Found in review of the first version of this pass, each red there:
accfx lx_w_us_after <<'R'
fn a() { let s = "HP:0001250_label"; }
R
accfx lx_w_joined <<'R'
fn a() { let s = "HP:0001250-HP:0001251"; let t = "HP:0001250.MONDO:0007947"; }
R
accfx lx_w_unclosed <<'R'
fn a() { let s = "HP:0001250 oops; }
R
accfx lx_w_unclosed_raw <<'R'
fn a() { let s = r#"HP:0001250 never
R
accfx lx_w_field <<'R'
fn a() { let x = S { hpo_id: "HP:0001250", hpo_label: "Seizure" }; }
R
accfx lx_w_field_twice <<'R'
fn a() { let x = S { hpo_id: "HP:0001250".into(), hpo_label: "Seizure".into() }; assert_eq!(y, "HP:0001250"); }
R
wcase lx_w_us_after 1 1        # an underscore AFTER the identifier does not hide it
wcase lx_w_joined 4 4          # two identifiers joined by - or . are two
run_tool --offline-map "${MAP}" "${WORK}/lx_w_joined"
if has "${WORK}/out" "unlabelled ids : 3 distinct"; then
  ok "accounting: joined identifiers are named as themselves (3 distinct of 4 occurrences), not as one mangled id"
else bad "accounting: a joined identifier was named with its neighbour's prefix attached" "${WORK}/out"; fi
wcase lx_w_unclosed 1 1        # after a string that never closes, the rest of the file is searched
wcase lx_w_unclosed_raw 1 1    # the same for a raw string
wcase lx_w_field 1 0           # the struct-field reader's pair is PAIRED
wcase lx_w_field_twice 2 1     # ...and a second use of that identifier on the same line is NOT
# Three planted faults that once survived the suite, each red on its fault now:
accfx lx_w_rawid <<'R'
fn a() { let t = f(r#"HP:0001250"#, "Seizure"); }
R
accfx lx_w_rawid_after <<'R'
fn a() { let t = f("Seizure", r##"HP:0001250"##); }
R
accfx lx_w_rawid_table <<'R'
const T: &[(&str, &str)] = &[
    (r#"HP:0001250"#, "Seizure"),
    (r"MONDO:0007947", "Marfan syndrome"),
];
R
accfx lx_w_us_tail <<'R'
fn a() { let s = "HP_0001250_label"; }
R
accfx lx_w_continued <<'R'
fn a() { let t = f("HP:0001\
    250", "Seizure"); }
R
wcase lx_w_rawid 1 0           # an identifier that is the whole of a raw string, paired by a chain reader
wcase lx_w_rawid_after 1 0     # the same, label first and two hashes
wcase lx_w_rawid_table 2 0     # the same in a table, one and no hashes
wcase lx_w_us_tail 1 1         # an underscore AFTER the underscore spelling does not hide it either
wcase lx_w_continued 1 0       # an identifier broken by a backslash-newline is judged, so it is PAIRED
run_tool --offline-map "${MAP}" "${WORK}/lx_w_continued"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1" && hasnt "${WORK}/out" "unlabelled ids"; then
  ok "accounting: an identifier continued over a line break is judged once and not also printed as a cut-off unchecked one"
else bad "accounting: a continued identifier should be ok=1 with no unlabelled line (got exit ${rc})" "${WORK}/out"; fi
if [ ${W_BAD} -eq 0 ]; then
  ok "accounting: twenty shapes each give the stated count (plain, byte, C, comments, underscore, PURL, joined, unclosed, struct fields, whole-value raw identifiers, a continued identifier)"
else bad "accounting: ${W_BAD} whole-file case(s) gave a different count"; fi
# A paired identifier is PAIRED and nothing else: one right pair, one occurrence, none unchecked.
accfx lx_w_pair <<'R'
fn a() { f("HP:0001250", "Seizure"); }
R
W_BAD=0     # its own count: a failure above must not read as a second failure here
wcase lx_w_pair 1 0
if [ ${W_BAD} -eq 0 ]; then ok "accounting: a paired identifier is counted once, as paired"
else bad "accounting: a plain right pair was miscounted"; fi
if [ ${ACC_BAD} -eq 0 ]; then
  ok "accounting: occurrences = paired + unchecked = grep truth over every file = header, over ${ACC_N} cases"
else bad "accounting: ${ACC_BAD} of ${ACC_N} raw-string cases dropped or invented an occurrence"; fi

accfx lx_raw_break <<'R'
fn f() { let blob = r#"["HP\
    :Imag99", "Zirli bloom"]"#; }
R
run_tool --offline-map "${MAP}" "${WORK}/lx_raw_break"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "pairs=0"; then
  ok "raw blob keeps the backslash and newline inside quoted text"
else bad "raw blob invented a continued identifier" "${WORK}/out"; fi

accfx lx_prefix_break <<'R'
fn f() { pair("HP\
    :Imag99", "Zirli drift"); }
R
W_BAD=0
wcase lx_prefix_break 1 0
run_tool --offline-map "${MAP}" "${WORK}/lx_prefix_break"; rc=$?
if [ $rc -eq 1 ] && [ "$W_BAD" -eq 0 ] && has "${WORK}/out" "mismatch=1"; then
  ok "continued prefix counts as one paired occurrence"
else bad "continued prefix must be counted and judged" "${WORK}/out"; fi

# finding 3: pasted escaped JSON in a raw string must not go quadratic
python3 - "${WORK}/lx_esc" <<'PYE'
import os, sys
d = sys.argv[1]; os.makedirs(d, exist_ok=True)
open(d + "/a.rs", "w").write('fn a() { let t = r#"' + '\\"x\\": 1, ' * 12000 + '"#; f("HP:0001250", "Seizure"); }\n')
PYE
if python3 - "${TOOL}" "${WORK}/lx_esc" "${MAP}" <<'PYE'
import subprocess, sys
try:
    subprocess.run([sys.argv[1], "--offline-map", sys.argv[3], sys.argv[2]], capture_output=True, timeout=10)
except subprocess.TimeoutExpired:
    sys.exit(1)
PYE
then ok "lexer: 130 KB raw blob of escaped quotes scans in under 10 s (was quadratic)"
else bad "lexer: escaped-quote blob did not finish in 10 s" "${WORK}/out"; fi

# From a real run -- word:word strings in ordinary code are not identifiers. Set aside
# only: unknown ALL-LOWERCASE prefix AND no digit in the local part. Counted, never OK.
mkdir -p "${WORK}/ns_only" "${WORK}/ns_real" "${WORK}/ns_bad" "${WORK}/ns_digit" "${WORK}/ns_known"
cat > "${WORK}/ns_only/A.java" <<'R'
class A { void f() { g("enable:sort", "off"); g("obo:id", "oboId"); } }
R
cat > "${WORK}/ns_real/A.java" <<'R'
class A { void f() { g("enable:sort", "off"); g("HP:0001250", "Seizure"); } }
R
cat > "${WORK}/ns_bad/A.java" <<'R'
class A { void f() { g("pg:catalog", "pg_extension"); g("HP:0001250", "Marfan syndrome"); } }
R
cat > "${WORK}/ns_digit/A.java" <<'R'
class A { void f() { g("B:1", "x"); } }
R
cat > "${WORK}/ns_known/A.java" <<'R'
class A { void f() { g("HP:abc", "Seizure"); } }
R
run_tool --offline-map "${MAP}" "${WORK}/ns_only"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "not id-shaped  : 2 pairs" && has "${WORK}/out" "set aside as not identifier-shaped" && hasnt "${WORK}/out" "UNRESOLVED"; then
  ok "shape: word:word code strings are set aside and counted, not UNRESOLVED (empty scan, exit 3, not a pass)"
else bad "shape: code-shaped strings should be counted as not id-shaped (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/ns_real"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1" && has "${WORK}/out" "not id-shaped  : 1 pair "; then
  ok "shape: real pair is judged OK while the code-shaped string is counted aside, in the header"
else bad "shape: real pair beside a code string (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/ns_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1"; then
  ok "shape: a wrong pair beside a code-shaped string is still a MISMATCH (exit 1)"
else bad "shape: wrong pair hidden by the set-aside rule (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/ns_digit"; rc=$?
if [ $rc -eq 4 ] && has "${WORK}/out" "unknown-prefix:B" && hasnt "${WORK}/out" "not id-shaped"; then
  ok "shape: unknown prefix WITH a digit stays UNRESOLVED (exit 4), not set aside (limit of the rule)"
else bad "shape: B:1 must remain UNRESOLVED (got exit ${rc})" "${WORK}/out"; fi
# From review: a real identifier with a digit-free local part (gene symbol) must
# never become VERDICT OK. Capitalised prefixes are never set aside.
mkdir -p "${WORK}/ns_hgnc" "${WORK}/ns_hgnc2" "${WORK}/ns_hgncjson" "${WORK}/ns_cap"
for d in ns_hgnc ns_hgnc2 ns_hgncjson ns_cap; do
  cat > "${WORK}/${d}/ok.java" <<'R'
class B { void f() { g("HP:0001250", "Seizure"); } }
R
done
cat > "${WORK}/ns_hgnc/A.java" <<'R'
class A { void f() { g("HGNC:CFTR", "Totally wrong label"); } }
R
cat > "${WORK}/ns_hgnc2/A.java" <<'R'
class A { void f() { g("HGNC:HLA-A", "Totally wrong label"); } }
R
cat > "${WORK}/ns_hgncjson/a.json" <<'R'
{"type": {"id": "HGNC:CFTR", "label": "Totally wrong label"}}
R
cat > "${WORK}/ns_cap/A.java" <<'R'
class A { void f() { g("Some:value", "x"); g("enable:sort", "off"); } }
R
for d in ns_hgnc ns_hgnc2 ns_hgncjson; do
  run_tool --offline-map "${MAP}" "${WORK}/${d}"; rc=$?
  if [ $rc -eq 4 ] && has "${WORK}/out" "unknown-prefix:HGNC" && hasnt "${WORK}/out" "VERDICT OK"; then
    ok "shape: capitalised unknown prefix, no digit (${d}) stays UNRESOLVED exit 4, never OK"
  else bad "shape: ${d} must stay UNRESOLVED exit 4 (got exit ${rc})" "${WORK}/out"; fi
done
run_tool --offline-map "${MAP}" "${WORK}/ns_cap"; rc=$?
if [ $rc -eq 4 ] && has "${WORK}/out" "unknown-prefix:Some" && has "${WORK}/out" "not id-shaped  : 1 pair "; then
  ok "shape: Some:value stays UNRESOLVED while enable:sort beside it is set aside"
else bad "shape: capitalised code string must stay judged (got exit ${rc})" "${WORK}/out"; fi
"${TOOL}" --offline-map "${MAP}" --json "${WORK}/ns.json" "${WORK}/ns_only" > /dev/null 2>&1
if python3 - "${WORK}/ns.json" <<'PYE'
import json, sys
j = json.load(open(sys.argv[1]))
l = j["not_identifier_shaped_pairs"]
sys.exit(0 if j["counts"]["not_identifier_shaped"] == len(l) == 2 and all(x["file"] and x["line"] for x in l) else 1)
PYE
then ok "shape: the JSON lists every pair that was set aside, with file and line"
else bad "shape: JSON does not list the set-aside pairs"; fi
run_tool --offline-map "${MAP}" "${WORK}/ns_known"; rc=$?
if [ $rc -eq 4 ] && has "${WORK}/out" "HP:abc" && hasnt "${WORK}/out" "not id-shaped"; then
  ok "shape: known prefix with a bad local part (HP:abc) is still judged, never set aside"
else bad "shape: HP:abc must still be judged (got exit ${rc})" "${WORK}/out"; fi

# L7 -- non-ASCII text outside strings (found on the real tree: it crashed the lexer)
run_tool --offline-map "${MAP}" "${WORK}/lx_unicode"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && hasnt "${WORK}/out" "Traceback"; then
  ok "lexer: non-ASCII identifier and comment text -> no crash, wrong pair reported"
else bad "lexer: non-ASCII source broke the lexer (got exit ${rc})" "${WORK}/out"; fi

# L8 -- losing sync is said out loud, and what came before it is still read
run_tool --offline-map "${MAP}" "${WORK}/lx_lostsync"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "lexer warnings : 1 place" && has "${WORK}/out" "a.rs:2" && has "${WORK}/out" "mismatch=1"; then
  ok "lexer: a string that never closes -> warning in the header naming a.rs:2, earlier pair still read"
else bad "lexer: an unterminated string should warn, not pass silently (got exit ${rc})" "${WORK}/out"; fi

# ── script and Markdown ───────────────────────────────────────────
# Shapes taken from a real TypeScript project on which the tool read 187 files
# and found no pair. Every "must NOT pair" line below is written so that pairing
# it would change the verdict of its case.
#
# expect <exit> <dir> <name> <needle>...   a needle starting with ! must be ABSENT
expect() {
  local want="$1" dir="$2" name="$3" miss=""; shift 3
  run_tool --offline-map "${MAP}" "${WORK}/${dir}"; local rc=$?
  [ $rc -eq "$want" ] || miss="exit ${rc}, wanted ${want}"
  local n
  for n in "$@"; do
    case "$n" in
      '!'*) hasnt "${WORK}/out" "${n#!}" || miss="${miss}; has '${n#!}'" ;;
      *)    has   "${WORK}/out" "$n"     || miss="${miss}; lacks '$n'" ;;
    esac
  done
  if [ -z "$miss" ]; then ok "$name"; else bad "$name (${miss})" "${WORK}/out"; fi
}
for d in sc_good sc_bad_obj sc_bad_stem sc_bad_call sc_bad_chain sc_table sc_bad_table sc_bad_comment \
         sc_under sc_unknown sc_lost sc_pos sc_tsx sc_ambig sc_ambig_bad md_good md_bad_link md_bad_fence \
         md_notscript sc_acc md_acc sc_name sc_unclosed sc_lostbc md_fence_char; do mkdir -p "${WORK}/${d}"; done

cat > "${WORK}/sc_good/a.ts" <<'T'
export const A = [
  { id: 'HP:0001250', label: 'Seizure', selected: false },
  { hpoId: "HP:0001250" as any, status: 'observed' as any, hpoLabel: `Seizure` },
  {
    diseaseId: 'MONDO:0007947',
    diseaseName: 'Marfan syndrome',
    hpoId: 'HP:0001250',
    hpoLabel: 'Seizure',
  },
  // className is not a label
  { id: 'NCIT:C51899', className: 'Breast Extraskeletal Osteosarcoma' },
];
// a ternary is not a property, and neither is a parameter list
const x = { a: cond ? id : 'NCIT:C51899', b: cond ? label : 'Breast Extraskeletal Osteosarcoma' };
function f(id: string, label = 'Breast Extraskeletal Osteosarcoma') { return { id: 'HP:0001250', 'label': 'Seizure' }; }
const c = ontologyClass('NCIT:C51899', 'Radical Cystoprostatectomy');
const d = new OntologyClass().setId('HP:0001250').setLabel('Seizure');
// a call with a third argument is not the (id, name) shape; its second string may be anything
const k = ontologyTerm('NCIT:C51899', 'Breast Extraskeletal Osteosarcoma', 3);
// a label built by joining strings is not a literal and is not judged
const e = { id: 'NCIT:C51899', label: 'Breast ' + rest };
// text that only LOOKS like the shape, inside a string, a regular expression and a template
const s = "{ id: 'NCIT:C5189', label: 'Radical Cystoprostatectomy' }";
const r = /{ id: 'NCIT:C5189', label: 'Seizure' }/;
const t = `{ id: 'NCIT:C5189', label: '${s}' }`;
// the label of one object is not lent to its neighbour
const g = [{ id: 'NCIT:C51899' }, { label: 'Breast Extraskeletal Osteosarcoma' }];
// nor to an object nested inside it
const h = { label: 'Breast Extraskeletal Osteosarcoma', inner: { id: 'NCIT:C51899' } };
// found in review, each made a false pair: someone else's label, a call that makes no term,
// a comment standing alone, a template with a substitution in it
const i1 = { id: 'NCIT:C51899', parentLabel: 'Breast Extraskeletal Osteosarcoma' };
const i2 = { hpoId: 'NCIT:C51899', groupLabel: 'Breast Extraskeletal Osteosarcoma' };
track('NCIT:C51899', 'Breast Extraskeletal Osteosarcoma');
// See the term Breast Extraskeletal Osteosarcoma (NCIT:C51899)
const i3 = { id: 'NCIT:C51899', label: `${name}` };
// escapes inside a string are resolved before it is judged
const j1 = { id: 'HP:0001250', label: 'S\x65izure' };
const j2 = { curie: 'MONDO:0007947', label: 'Marfan\u0020syndrome' };
// a template may hold an escaped backtick, and a slash after return starts a regular expression
const j3 = `a \` b`;
function q(x) { return /it's/.test(x); }
T
cat > "${WORK}/sc_bad_obj/a.js" <<'T'
module.exports = [{
  id: "NCIT:C5189",
  selected: false,
  label: "Radical Cystoprostatectomy"
}];
T
cat > "${WORK}/sc_bad_stem/a.ts" <<'T'
const m = { diseaseId: 'MONDO:0007947', hpoLabel: 'Seizure', hpoId: 'HP:0001250', diseaseLabel: 'Seizure' };
T
cat > "${WORK}/sc_bad_call/a.mjs" <<'T'
const c = ontologyClass( 'NCIT:C5189' , "Radical Cystoprostatectomy" );
T
cat > "${WORK}/sc_bad_chain/a.jsx" <<'T'
const d = new OntologyClass().setId('NCIT:C5189').setLabel('Radical Cystoprostatectomy');
T
cat > "${WORK}/sc_table/a.ts" <<'T'
export const ABBR: Record<string, string> = {
  'HP:0001250': 'SZ',   // Seizure
  'MONDO:0007947': 'Marfan syndrome',   // the value is the name here, the comment is not
  // a comment on the NEXT line belongs to nothing
  'NCIT:C51899': 'RC',
  // Breast Extraskeletal Osteosarcoma
  'NCIT:C51899': 'RC', other: 1,  // Breast Extraskeletal Osteosarcoma
  Mild: 'observed;HP:0001250', // Seizure (HP:0001250)
  'HP:0001250': 'SZ', // Seizure (HP:0001250)
  Sev: 'observed;HP:0001250', /// Seizure (HP:0001250)
};
T
cat > "${WORK}/sc_bad_table/a.ts" <<'T'
export const ABBR = {
  'NCIT:C5189': 'RC',   // Radical Cystoprostatectomy
};
T
cat > "${WORK}/sc_bad_comment/a.ts" <<'T'
const M = {
  Mild: 'observed;NCIT:C5189', // Radical Cystoprostatectomy (NCIT:C5189)
};
T
cat > "${WORK}/sc_under/a.ts" <<'T'
const u = {
  id: 'user_1',
  label: 'Someone'
};
T
cat > "${WORK}/sc_unknown/a.ts" <<'T'
const u = { id: 'Zzz:12', label: 'something' };
T
cat > "${WORK}/sc_lost/a.ts" <<'T'
const a = { id: 'HP:0001250', label: 'Seizure' };
const broken = 'this string never closes;
const b = { id: 'NCIT:C5189', label: 'Radical Cystoprostatectomy' };
T
cat > "${WORK}/sc_pos/a.ts" <<'T'
const a = { id: 'HP:0001250', label: 'Seizure', note: 'HP:0001250' };
T
cat > "${WORK}/sc_tsx/a.tsx" <<'T'
export const Row = () => (
  <tr data-term={{ id: 'NCIT:C5189', label: 'Radical Cystoprostatectomy' }}>
    <td>HP:0001250</td>
  </tr>
);
T
cat > "${WORK}/sc_ambig/a.ts" <<'T'
const a = { id: 'HP:0001250', name: 'sz-short', label: 'Seizure' };
T
cat > "${WORK}/sc_ambig_bad/a.ts" <<'T'
const a = { id: 'NCIT:C5189', name: 'Seizure', label: 'Radical Cystoprostatectomy' };
T
cat > "${WORK}/sc_name/a.ts" <<'T'
const a = { termId: 'NCIT:C5189', displayName: 'Radical Cystoprostatectomy' };
T
cat > "${WORK}/md_good/a.md" <<'T'
An individual with [Seizure HP:0001250](https://example.org/term/HP:0001250), or with [Marfan syndrome 
MONDO:0007947](https://example.org/term/MONDO:0007947), or [Seizure (HP:0001250)](https://example.org/x).

```typescript
export const SHELF = [
  { id: 'NCIT:C51899', label: 'Radical Cystoprostatectomy' },
];
const s = 'a string that never closes
```
T
cat > "${WORK}/md_bad_link/a.md" <<'T'
See [Radical Cystoprostatectomy
NCIT:C5189](https://example.org/term/NCIT:C5189).
T
cat > "${WORK}/md_bad_fence/a.md" <<'T'
~~~js
const SHELF = [{ id: 'NCIT:C5189', label: 'Radical Cystoprostatectomy' }];
~~~
T
cat > "${WORK}/md_notscript/a.md" <<'T'
Write { id: 'NCIT:C5189', label: 'Radical Cystoprostatectomy' } in the config, don't forget.

```text
{ id: 'NCIT:C5189', label: 'Radical Cystoprostatectomy' }
```
T
# Identifiers in places no reader pairs: all must still be COUNTED.
cat > "${WORK}/sc_acc/a.tsx" <<'T'
const a = { id: 'HP:0001250', label: 'Seizure' };
const b = `text ${f({ k: 'HP:0000002' })} and HP:0000003`;
const c = /HP:0000004/.test(x) ? 1 : 2;
/* HP:0000005 in a block comment */
const d = <td>HP:0000006</td>;
const e = 'broken HP:0000007
const f = "https://example.org/obo/HP_0000008 and MONDO:0000009";
const g = 'HP:0000010-HP:0000011';
const h = 'hp:0000012 in a string is counted in any spelling';
function z(so:string, hp:number, go:boolean) { return GO; }
const i = <td>hp:0000013 and NCBITaxon:9606 and obo/NCBITaxon_9606</td>;
T
cat > "${WORK}/sc_lostbc/a.mts" <<'T'
const a = { id: 'HP:0001250', label: 'Seizure' };
/* this comment never closes
const b = { id: 'NCIT:C5189', label: 'Radical Cystoprostatectomy' };
T
cat > "${WORK}/md_fence_char/a.markdown" <<'T'
```ts
const a = { id: 'HP:0001250', label: 'Seizure' };
~~~
const b = { id: 'NCIT:C5189', label: 'Radical Cystoprostatectomy' };
```
T
cat > "${WORK}/sc_unclosed/a.ts" <<'T'
const a = [{ id: 'NCIT:C5189', label: 'Radical Cystoprostatectomy'
T
cat > "${WORK}/md_acc/a.md" <<'T'
[Seizure HP:0001250](https://example.org/term/HP:0001250) and HP:0000002 in prose,
`HP:0000003` in code, obo/HP_0000004 in a path, hp:0000006 and Mondo:0000007 written small.

    id: HP:0001250
    label: Seizure

```json
{ "id": "HP:0001250", "label": "Seizure", "see": "MONDO:0000005" }
```
T

expect 0 sc_good "script: objects on one line and many, quoted keys, casts, call, chain -> 3 pairs, all right" \
  "pairs found    : 3" "ok=3" '!lexer warnings'
expect 1 sc_bad_obj   "script: wrong label in an object, another property between the two -> MISMATCH" "mismatch=1" "a.js:2"
expect 1 sc_bad_stem  "script: two ids in one object are paired by their key stems, not by order" "mismatch=1" "ok=1" "MONDO:0007947"
expect 1 sc_bad_call  "script: wrong label in call arguments, single and double quotes -> MISMATCH" "mismatch=1"
expect 1 sc_bad_chain "script: wrong label in setId().setLabel() -> MISMATCH" "mismatch=1"
# three pairs: the two table rows, and the "// Seizure (HP:0001250)" comment
expect 0 sc_table     "script: id-keyed table reads the comment that ends the line, or the value; not a comment on the next line" \
  "pairs found    : 3" "ok=3"
expect 1 sc_bad_table   "script: id-keyed table with the wrong name in its comment -> MISMATCH" "mismatch=1" "written='Radical Cystoprostatectomy'"
expect 1 sc_bad_comment "script: // Name (ID) with the wrong name -> MISMATCH" "mismatch=1"
expect 3 sc_under     "script: id: 'user_1' is not an identifier in script -> EMPTY SCAN, not a pair" "EMPTY SCAN"
expect 4 sc_unknown   "script: an unknown prefix beside a label is UNRESOLVED, never dropped" "unknown-prefix:Zzz"
expect 1 sc_lost      "script: a string that never closes costs its own line only, and is said out loud" \
  "lexer warnings : 1 place" "a.ts:2" "mismatch=1" "ok=1" "a.ts:3"
expect 1 sc_tsx       "script: an object inside JSX braces is read" "mismatch=1"
expect 0 sc_ambig     "script: label and name both present -> passes when either is the term's name" "ok=1"
expect 1 sc_ambig_bad "script: label and name both present, the label wrong, the name another term's -> MISMATCH" "mismatch=1"
expect 1 sc_unclosed  "script: an object the file never closes is still read" "mismatch=1"
expect 0 sc_lostbc     "script: after a block comment that never closes nothing is read as code, and it is said" \
  "lexer warnings : 1 place" "a.mts:2" "ok=1" "unlabelled ids : 1 distinct"
expect 1 md_fence_char "markdown: a fence opened with backticks is not closed by tildes" "mismatch=1" "ok=1"
expect 3 sc_name      "script: displayName beside termId is not taken for a label" "EMPTY SCAN" "unlabelled ids : 1 distinct"
expect 0 md_good      "markdown: link text ending in an id, split across a line, in parentheses; a ts fence" \
  "pairs found    : 3" "ok=3" '!lexer warnings'
expect 1 md_bad_link  "markdown: wrong name in link text split across two lines -> MISMATCH" "mismatch=1"
expect 1 md_bad_fence "markdown: wrong pair inside a ~~~js fence -> MISMATCH" "mismatch=1"
expect 3 md_notscript "markdown: the object shape in prose and in a text fence is not read, and is counted" \
  "EMPTY SCAN" "unlabelled ids : 1 distinct" '!lexer warnings'

# Accounting: the number of occurrences is a plain grep, not the tool's own count.
# sc_good has 7 paired OCCURRENCES behind its 3 distinct pairs
for spec in "sc_good:9" "sc_table:5" "sc_pos:1" "sc_acc:1" "md_good:4" "md_acc:3" "sc_lost:2" "md_notscript:0"; do
  d="${spec%%:*}"; want_paired="${spec##*:}"
  "${TOOL}" --offline-map "${MAP}" --json "${WORK}/acc.json" "${WORK}/${d}" > "${WORK}/out" 2>&1
  truth=$(cat "${WORK}/${d}"/* | grep -o -i -E '(HP|MONDO)[:_][0-9]{7}|NCIT:C[0-9]+|NCBITaxon[:_]9606' | wc -l | tr -d ' ')
  verdict=$(python3 - "${WORK}/acc.json" "${WORK}/out" "${truth}" "${want_paired}" <<'PYE'
import json, re, sys
j = json.load(open(sys.argv[1]))["script_ids"]
out = open(sys.argv[2]).read()
truth, want = int(sys.argv[3]), int(sys.argv[4])
m = re.search(r"unlabelled ids : (\d+) distinct identifiers? in script.*?(?:\[(\d+) occurrences\])?\n", out)
hdr = (int(m.group(2)) if m and m.group(2) else int(m.group(1))) if m else 0
ok = (j["occurrences"] == truth and j["paired"] == want
      and j["paired"] + j["unchecked"] == truth and j["unchecked"] == hdr)
print("OK" if ok else "BAD occ=%s paired=%s unchecked=%s truth=%s want_paired=%s header=%s"
      % (j["occurrences"], j["paired"], j["unchecked"], truth, want, hdr))
PYE
)
  if [ "${verdict}" = "OK" ]; then ok "account: ${d} -> every identifier a grep finds is counted, ${want_paired} paired, the rest printed"
  else bad "account: ${d} ${verdict}" "${WORK}/out"; fi
done

# ── not a label ──────────────────────────────────────────────────────────────
# Measured on twelve real projects: 50 of 72 reported mismatches were two
# strings side by side in test code where the second was never a name.
for d in nl_ids nl_num nl_snake nl_again nl_word nl_mixed nl_rust nl_so_ok nl_so_bad nl_go_bad nl_judged nl_prefix nl_unres nl_syn nl_real nl_field nl_anchor nl_fieldun nl_swap nl_uberon; do mkdir -p "${WORK}/${d}"; done
cat > "${WORK}/nl_ids/t.py" <<'T'
pairs = [("NCIT:C5189", "HP:0001250"), ("NCIT:C5189", "MONDO_0007947")]
T
cat > "${WORK}/nl_num/t.py" <<'T'
scores = [("NCIT:C5189", "0.35"), ("NCIT:C5189", "42")]
T
cat > "${WORK}/nl_snake/t.py" <<'T'
edges = [("NCIT:C5189", "is_marker_for"), ("NCIT:C5189", "cell_type")]
T
cat > "${WORK}/nl_again/t.py" <<'T'
same = [("NCIT:C5189", "NCIT C5189"), ("NCIT:C5189", "C5189")]
T
# One plain word IS judged: it may be a wrong name, and that is the tool's whole job.
cat > "${WORK}/nl_word/t.py" <<'T'
x = ontologyClass("NCIT:C5189", "tissue")
T
# A right pair and a wrong pair beside three that are not labels: both still judged.
cat > "${WORK}/nl_mixed/t.py" <<'T'
a = [("HP:0001250", "Seizure"), ("NCIT:C5189", "Radical Cystoprostatectomy"),
     ("HP:0001250", "HP:0001250"), ("HP:0001250", "has_phenotype"), ("HP:0001250", "1250")]
T
# Rust: a label on both sides, one of them an identifier -> the other one is judged.
cat > "${WORK}/nl_rust/a.rs" <<'R'
fn f() { let a = T::new("Radical Cystoprostatectomy", "NCIT:C5189", "is_marker_for"); }
fn g() { let b = T::new("has_phenotype", "NCIT:C5189", "Radical Cystoprostatectomy"); }
R
# Found in review: Sequence Ontology names and the Gene Ontology roots ARE written
# with underscores. The ontology decides, not the spelling.
cat > "${WORK}/nl_so_ok/t.py" <<'T'
v = [("SO:0001583", "missense_variant"), ("GO:0008150", "biological_process")]
T
cat > "${WORK}/nl_so_bad/t.py" <<'T'
v = [("SO:0001583", "synonymous_variant")]
T
cat > "${WORK}/nl_go_bad/t.py" <<'T'
v = [("GO:0008150", "molecular_function")]
T
# Each of these is judged, and wrong: capitals with underscores, a phrase that
# starts with a code name, a non-ASCII letter, the local number inside a phrase,
# a word_number whose prefix is not an ontology's.
cat > "${WORK}/nl_judged/t.py" <<'T'
v = [("NCIT:C5189", "SEIZURE_DISORDER_TYPE"), ("NCIT:C5189", "cell_type of neuron"), ("NCIT:C5189", "δ-cell"),
     ("NCIT:C5189", "Tumour type C5189 variant"), ("NCIT:C5189", "Grade_3")]
T
cat > "${WORK}/nl_prefix/t.py" <<'T'
v = [("NCIT:C5189", "NCIT"), ("NCIT:C5189", "ncbitaxon")]
T
# An identifier that cannot be looked up keeps its snake_case partner as UNRESOLVED:
# setting it aside would turn "cannot determine" into "nothing to see".
cat > "${WORK}/nl_unres/t.py" <<'T'
v = [("NCIT:C99999999", "is_marker_for")]
T
# From the second review and a second batch of real projects.
# A term with ONE underscore synonym does not make every code name beside it a name...
cat > "${WORK}/nl_syn/t.py" <<'T'
v = [("HP:0000006", "has_inheritance")]
T
# ...but the synonym itself, and real labels that look like a prefix, a field word or one letter, are right.
cat > "${WORK}/nl_real/t.py" <<'T'
v = [("HP:0000006", "monoallelic_autosomal"), ("OMIT:0032682", "HP"), ("ECO:0000000", "evidence"), ("GO:0003674", "F")]
T
cat > "${WORK}/nl_field/t.py" <<'T'
v = [("NCIT:C5189", "name"), ("NCIT:C5189", "category"), ("NCIT:C5189", "P"), ("NCIT:C5189", "Name"),
     ("NCIT:C5189", "evidence")]   # a term is called "evidence", but in another ontology
T
# An identifier followed by more words is a phrase, and word_word with no digit is not an identifier.
cat > "${WORK}/nl_anchor/t.py" <<'T'
v = [("NCIT:C5189", "HP:0001251 ataxia"), ("NCIT:C5189", "GO_fast")]
T
cat > "${WORK}/nl_fieldun/t.py" <<'T'
v = [("NCIT:C99999999", "name")]
T
# Found in review: two real terms swapped, written in lower case, must be caught.
cat > "${WORK}/nl_swap/t.py" <<'T'
v = [("NCIT:C48910", "source"), ("NCIT:C25683", "subject"), ("NCIT:C48910", "name")]
T
cat > "${WORK}/nl_uberon/t.py" <<'T'
v = [("NCIT:C190111", "Uberon")]
T
expect 1 nl_swap    "not a label: a swap of two real terms that are field words is a MISMATCH; a field word no term is called is set aside" "mismatch=2" "not a label    : 1 pair" "a field name"
# When the label search cannot be asked, a field word is JUDGED (noise), never hidden.
OTV_TEST_SEARCH_FAILS=1 "${TOOL}" --offline-map "${MAP}" "${WORK}/nl_field" > "${WORK}/out" 2>&1; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=4" && has "${WORK}/out" "not a label    : 1 pair" && has "${WORK}/out" "one character"; then
  ok "not a label: if the ontology cannot be asked about a field word, the pair is judged, not set aside"
else bad "not a label: an unanswerable search should judge field words (got exit ${rc})" "${WORK}/out"; fi
expect 0 nl_uberon  "not a label: a term really labelled like an ontology's name is right" "ok=1" '!not a label'
# A field word that is only another term's synonym is still set aside.
printf 'HP:Imag65\tZirli glint\ttitle\n' >> "${MAP}"
printf '%s\n' 'v = [("HP:Imag99", "title")]' > "${WORK}/nl_other_syn.py"
expect 3 nl_other_syn.py "field word found only as another term's synonym" "a field name" "pairs=0"
expect 3 nl_syn     "not a label: a code name beside a term that merely HAS an underscore synonym is set aside" "not a label    : 1 pair" "a code name"
expect 0 nl_real    "not a label: a synonym with underscores, and labels that are HP, evidence or one letter, are right names" "ok=2" "synonym=2" '!not a label'
expect 1 nl_field   "not a label: bare field words and one letter are set aside; a capitalised word is judged" "not a label    : 4 pairs" "a field name" "one character" "mismatch=1" "written='Name'"
expect 1 nl_anchor  "not a label: an identifier followed by words, and word_word without a digit, are judged" "mismatch=2" '!not a label'
expect 4 nl_fieldun "not a label: a field word beside an identifier that cannot be looked up stays UNRESOLVED" "unresolved=1" '!not a label'
expect 0 nl_so_ok  "not a label: missense_variant and biological_process are real names and are judged right" "ok=2" '!not a label'
expect 1 nl_so_bad "not a label: a wrong Sequence Ontology name is a MISMATCH, not set aside" "mismatch=1" '!not a label'
expect 1 nl_go_bad "not a label: a wrong Gene Ontology root is a MISMATCH, not set aside" "mismatch=1" '!not a label'
expect 1 nl_judged "not a label: capitals, phrases, non-ASCII letters and unknown word_number forms are all judged" "mismatch=5" '!not a label'
expect 3 nl_prefix "not a label: the bare name of an ontology is set aside" "not a label    : 2 pairs" "an ontology's name"
expect 4 nl_unres  "not a label: a code name beside an identifier that cannot be looked up stays UNRESOLVED" "unresolved=1" '!not a label'
expect 3 nl_ids   "not a label: another identifier beside an identifier is set aside, not a mismatch" "not a label    : 2 pairs" "another identifier" "EMPTY SCAN"
expect 3 nl_num   "not a label: a number is set aside" "not a label    : 2 pairs" "no letters"
expect 3 nl_snake "not a label: a field or relation name is set aside" "not a label    : 2 pairs"
expect 3 nl_again "not a label: the identifier written again is set aside" "not a label    : 2 pairs" "the identifier again"
expect 1 nl_word  "not a label: one plain word is still judged, and reported when wrong" "mismatch=1" '!not a label'
expect 1 nl_mixed "not a label: real pairs beside set-aside ones are still judged, and every reason is named" "ok=1" "mismatch=1" "not a label    : 3 pairs" "a code name" "no letters" "another identifier"
expect 1 nl_rust  "not a label: with a candidate on both sides, the one that is a name is judged, whichever side it is on" "mismatch=2" "written='Radical Cystoprostatectomy'" '!not a label'
"${TOOL}" --offline-map "${MAP}" --json "${WORK}/nl.json" "${WORK}/nl_mixed" > /dev/null 2>&1
if python3 - "${WORK}/nl.json" <<'PYE'
import json, sys
j = json.load(open(sys.argv[1]))
l = j["not_a_label_pairs"]
sys.exit(0 if j["counts"]["not_a_label"] == len(l) == 3 and all(x["file"] and x["line"] and x["why"] for x in l) else 1)
PYE
then ok "not a label: the JSON lists every pair set aside, with file, line and why"
else bad "not a label: JSON does not list the set-aside pairs"; fi
"${TOOL}" --offline-map "${MAP}" --json "${WORK}/nl.json" "${WORK}/nl_ids" > "${WORK}/out" 2>&1
if python3 - "${WORK}/nl.json" <<'PYE' && has "${WORK}/out" "2 set aside as not a label"
import json, sys
j = json.load(open(sys.argv[1]))
l = j["not_a_label_pairs"]
sys.exit(0 if j["verdict"] == "EMPTY-SCAN" and j["counts"]["not_a_label"] == len(l) == 2 and all(x["why"] for x in l) else 1)
PYE
then ok "not a label: an empty scan still says how many were set aside, and the JSON says why"
else bad "not a label: the empty-scan report lost the set-aside pairs" "${WORK}/out"; fi

# ── food and environment prefixes ────────────────────────────────────────────
mkdir -p "${WORK}/env_ok" "${WORK}/env_bad"
cat > "${WORK}/env_ok/m.yaml" <<'Y'
ingredients:
- term:
    id: FOODON:03315426
    label: yeast extract
- term:
    id: ENVO:00002006
    label: liquid water
Y
cat > "${WORK}/env_bad/m.yaml" <<'Y'
ingredients:
- term:
    id: ENVO:00002006
    label: yeast extract
Y
expect 0 env_ok  "prefixes: FOODON and ENVO terms are judged, not left as unknown prefixes" "ok=2" '!unknown-prefix'
expect 1 env_bad "prefixes: a wrong name beside an ENVO identifier is a MISMATCH" "mismatch=1"

# ── JSON label beside name, skipped dirs, retired terms ──────────────────────
# Fixtures are synthetic.
mkdir -p "${WORK}/j88_ok" "${WORK}/j88_bad" "${WORK}/j88_only" "${WORK}/j88_skip/build/site" "${WORK}/j88_skip/node_modules/x" "${WORK}/j88_skip/src" "${WORK}/j88_obs" "${WORK}/j88_obsbad"
cat > "${WORK}/j88_ok/n.json" <<'J'
{"nodes": [{"id": "HP:0001250", "label": "PhenotypicFeature", "name": "Seizure"}]}
J
cat > "${WORK}/j88_bad/n.json" <<'J'
{"nodes": [{"id": "HP:0001250", "label": "PhenotypicFeature", "name": "Marfan syndrome"}]}
J
cat > "${WORK}/j88_only/n.json" <<'J'
{"nodes": [{"id": "HP:0001250", "label": "Marfan syndrome"}]}
J
cat > "${WORK}/j88_skip/build/site/t.json" <<'J'
{"id": "HP:0001250", "label": "Seizure"}
J
cp "${WORK}/j88_skip/build/site/t.json" "${WORK}/j88_skip/node_modules/x/t.json"
cat > "${WORK}/j88_skip/src/ok.json" <<'J'
{"id": "HP:0001250", "label": "Seizure"}
J
cat > "${WORK}/j88_obs/n.json" <<'J'
{"id": "GO:0016575", "label": "histone deacetylation"}
J
cat > "${WORK}/j88_obsbad/n.json" <<'J'
{"id": "GO:0016575", "label": "apoptotic process"}
J

run_tool --offline-map "${MAP}" "${WORK}/j88_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1 " && has "${WORK}/out" "mismatch=0"; then
  ok "name over label: JSON right name + category label -> OK (name checked, category ignored)"
else bad "name over label: right name + category label should read OK (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/j88_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "written='Marfan syndrome'"; then
  ok "name over label: JSON wrong name + category label -> MISMATCH on the name"
else bad "name over label: wrong name should read MISMATCH on the name (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/j88_only"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "written='Marfan syndrome'"; then
  ok "name over label: JSON object with only label -> label checked, as before"
else bad "name over label: label-only object should be checked as before (got exit ${rc})" "${WORK}/out"; fi

run_tool --offline-map "${MAP}" "${WORK}/j88_skip"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "skipped dirs   : 2 directories NOT read" \
   && has "${WORK}/out" "build (1)" && has "${WORK}/out" "node_modules (1)" && has "${WORK}/out" "files read     : 1"; then
  ok "skipped dirs: skipped build/ and node_modules/ are named with counts and still not read"
else bad "skipped dirs: skipped dirs should be named, counted, not read (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/j88_ok"
if hasnt "${WORK}/out" "skipped dirs"; then ok "skipped dirs: no skipped-dirs line when nothing readable was skipped (control)"
else bad "skipped dirs: skipped-dirs line printed with nothing skipped" "${WORK}/out"; fi

run_tool --offline-map "${MAP}" "${WORK}/j88_obs"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "obsolete=1" && has "${WORK}/out" "mismatch=0"; then
  ok "retired term: retired term ('obsolete ' + written name) -> OBSOLETE, not MISMATCH"
else bad "retired term: retired term with matching name should read OBSOLETE (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/j88_obsbad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "obsolete=0"; then
  ok "retired term: retired term with a DIFFERENT name still MISMATCH (control)"
else bad "retired term: retired term with a different name must stay MISMATCH (got exit ${rc})" "${WORK}/out"; fi


# ── Deferral count, the obsolete flag, YAML names, retired synonyms ──────────
# Fixtures are synthetic. jcount <report.json> <key> prints counts[key] or MISSING.
jcount() { python3 -c '
import json, sys
try: print(json.load(open(sys.argv[1]))["counts"].get(sys.argv[2], "MISSING"))
except Exception as e: print("UNREADABLE")' "$1" "$2"; }

# A label that gave way to the name beside it is SAID, in text and in --json.
mkdir -p "${WORK}/j91_def" "${WORK}/j91_none"
cat > "${WORK}/j91_def/n.json" <<'J'
{"nodes": [{"id": "HP:0001250", "label": "Ataxia", "name": "Seizure"}]}
J
cat > "${WORK}/j91_none/n.json" <<'J'
{"nodes": [{"id": "HP:0001250", "label": "Seizure"}]}
J
run_tool --offline-map "${MAP}" --json "${WORK}/j91_def.json" "${WORK}/j91_def"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "label deferred to name: 1" && [ "$(jcount "${WORK}/j91_def.json" label_deferred_to_name)" = "1" ]; then
  ok "deferral: wrong one-word label beside a right name -> OK, and the deferral is printed and in --json (1)"
else bad "deferral: deferral should be printed and counted in --json (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" --json "${WORK}/j91_none.json" "${WORK}/j91_none"; rc=$?
if [ $rc -eq 0 ] && hasnt "${WORK}/out" "label deferred to name" && [ "$(jcount "${WORK}/j91_none.json" label_deferred_to_name)" = "0" ]; then
  ok "deferral: no name beside the label -> no deferral line, --json count 0 (control)"
else bad "deferral: nothing deferred must print nothing and count 0 (got exit ${rc})" "${WORK}/out"; fi

# A deferral is counted only where a pair is made: a node whose id is not a CURIE
# is never checked, so a category label beside a name there defers nothing.
mkdir -p "${WORK}/j91_nocurie"
cat > "${WORK}/j91_nocurie/n.json" <<'J'
{"nodes": [{"id": "not-a-curie", "label": "Drug", "name": "thing"}, {"id": "HP:0001250", "label": "Seizure"}]}
J
run_tool --offline-map "${MAP}" --json "${WORK}/j91_nocurie.json" "${WORK}/j91_nocurie"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "pairs=1" && hasnt "${WORK}/out" "label deferred to name" && [ "$(jcount "${WORK}/j91_nocurie.json" label_deferred_to_name)" = "0" ]; then
  ok "deferral: non-CURIE id + category label + name -> not checked, so no deferral line and --json count 0"
else bad "deferral: an unchecked node must not count as a deferral (got exit ${rc})" "${WORK}/out"; fi

# OBSOLETE needs OLS4's obsolete FLAG, not just an "obsolete " label prefix.
# The offline map carries the flag in an optional 4th column reading `obsolete`.
M91="${WORK}/m91.tsv"
printf 'GO:9100001\tobsolete live-looking name\t\n' > "${M91}"               # prefix, NO flag
printf 'GO:9100002\tretired without prefix\t\tobsolete\n' >> "${M91}"        # flag, no prefix
mkdir -p "${WORK}/j91_noflag" "${WORK}/j91_flag"
cat > "${WORK}/j91_noflag/n.json" <<'J'
{"id": "GO:9100001", "label": "live-looking name"}
J
cat > "${WORK}/j91_flag/n.json" <<'J'
{"id": "GO:9100002", "label": "retired without prefix"}
J
run_tool --offline-map "${M91}" "${WORK}/j91_noflag"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "obsolete=0"; then
  ok "obsolete flag: 'obsolete ' label prefix WITHOUT the obsolete flag -> MISMATCH, not OBSOLETE"
else bad "obsolete flag: prefix without the flag must not read OBSOLETE (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${M91}" "${WORK}/j91_flag"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "obsolete=1" && has "${WORK}/out" "mismatch=0"; then
  ok "obsolete flag: obsolete FLAG carried by the offline map -> OBSOLETE (flag reached, no prefix needed)"
else bad "obsolete flag: the flagged term must read OBSOLETE (got exit ${rc})" "${WORK}/out"; fi

# Name-over-label for YAML too (plain id/label/name keys at one indent; the `- id:` list
# layout has its own cases below).
mkdir -p "${WORK}/y91_ok" "${WORK}/y91_bad" "${WORK}/y91_only" "${WORK}/y91_two"
cat > "${WORK}/y91_ok/p.yaml" <<'Y'
node:
  id: HP:0001250
  label: PhenotypicFeature
  name: Seizure
Y
cat > "${WORK}/y91_bad/p.yaml" <<'Y'
node:
  id: HP:0001250
  label: PhenotypicFeature
  name: Marfan syndrome
Y
cat > "${WORK}/y91_only/p.yaml" <<'Y'
node:
  id: HP:0001250
  label: Marfan syndrome
Y
cat > "${WORK}/y91_two/p.yaml" <<'Y'
first:
  id: HP:0001250
  label: PhenotypicFeature
  name: Seizure
second:
  id: HP:0000006
  label: Disease
  name: Autosomal dominant inheritance
Y
run_tool --offline-map "${MAP}" --json "${WORK}/y91_ok.json" "${WORK}/y91_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "mismatch=0" && has "${WORK}/out" "label deferred to name: 1" && [ "$(jcount "${WORK}/y91_ok.json" label_deferred_to_name)" = "1" ]; then
  ok "YAML name: YAML right name + category label -> OK (name checked), deferral counted"
else bad "YAML name: YAML right name + category label should read OK (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/y91_bad"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "written='Marfan syndrome'"; then
  ok "YAML name: YAML wrong name + category label -> MISMATCH on the name"
else bad "YAML name: YAML wrong name should read MISMATCH on the name (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/y91_only"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "written='Marfan syndrome'" && hasnt "${WORK}/out" "label deferred to name"; then
  ok "YAML name: YAML with only a label -> label checked, as before (control)"
else bad "YAML name: YAML label-only should be checked as before (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" "${WORK}/y91_two"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=2 " && has "${WORK}/out" "label deferred to name: 2"; then
  ok "YAML name: two neighbouring YAML mappings each take their OWN name (no borrowing across ids)"
else bad "YAML name: neighbouring nodes must not borrow each other's name (got exit ${rc})" "${WORK}/out"; fi

# A retired term whose written name is one of its SYNONYMS reads OBSOLETE, not
# SYNONYM (the synonym branch used to run first). Real cases: GO:0033387, GO:0046323,
# GO:0070997. Labels and synonyms below are synthetic stand-ins; no network, offline map.
M914="${WORK}/m914.tsv"
printf 'GO:0033387\tobsolete retired term one\tretired one synonym\tobsolete\n' > "${M914}"
printf 'GO:0046323\tobsolete retired term two\tretired two synonym|second two synonym\tobsolete\n' >> "${M914}"
printf 'GO:0070997\tobsolete retired term three\tretired three synonym\tobsolete\n' >> "${M914}"
printf 'GO:9140001\tlive term\tlive synonym\n' >> "${M914}"
mkdir -p "${WORK}/j914_syn" "${WORK}/j914_other" "${WORK}/j914_live"
cat > "${WORK}/j914_syn/n.json" <<'J'
[{"id": "GO:0033387", "label": "retired one synonym"},
 {"id": "GO:0046323", "label": "retired two synonym"},
 {"id": "GO:0046323", "label": "second two synonym"},
 {"id": "GO:0070997", "label": "retired three synonym"}]
J
cat > "${WORK}/j914_other/n.json" <<'J'
{"id": "GO:0033387", "label": "something unrelated"}
J
cat > "${WORK}/j914_live/n.json" <<'J'
{"id": "GO:9140001", "label": "live synonym"}
J
run_tool --offline-map "${M914}" --json "${WORK}/j914.json" "${WORK}/j914_syn"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "obsolete=4" && has "${WORK}/out" "synonym=0" && has "${WORK}/out" "mismatch=0"; then
  ok "retired term: retired terms written by a SYNONYM (GO:0033387, GO:0046323 twice, GO:0070997) -> OBSOLETE x4, not SYNONYM"
else bad "retired term: retired term written by a synonym must read OBSOLETE (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${M914}" "${WORK}/j914_other"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "obsolete=0"; then
  ok "retired term: retired term written by an unrelated name -> MISMATCH (control)"
else bad "retired term: retired term with an unrelated name must stay MISMATCH (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${M914}" "${WORK}/j914_live"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "synonym=1" && has "${WORK}/out" "obsolete=0"; then
  ok "retired term: a LIVE term written by its synonym still reads SYNONYM (control)"
else bad "retired term: live term + synonym must still read SYNONYM (got exit ${rc})" "${WORK}/out"; fi

# YAML list items. Found on a real file: a public knowledge graph's source writes every node as
# `-   id: X` (32,783 lines) and the reader took only a line that STARTS with `id:` (225).
# The other 99% were neither judged nor counted. Each case below is a shape from that
# file or its obvious neighbour; yids prints "occurrences paired unchecked".
yfx() { mkdir -p "${WORK}/$1"; cat > "${WORK}/$1/p.yaml"; }
yids() { python3 -c '
import json, sys
try:
    j = json.load(open(sys.argv[1]))["yaml_ids"]; print(j["occurrences"], j["paired"], j["unchecked"])
except Exception as e: print("UNREADABLE")' "$1"; }
yfx ylist_ok <<'Y'
nodes:
    -   id: HP:0001250
        label: Seizure
    -   id: MONDO:0007947
        label: Marfan syndrome
Y
yfx ylist_bad <<'Y'
nodes:
  - id: HP:0001250
    label: Marfan syndrome
  - id: MONDO:0007947
    label: Seizure
Y
yfx ylist_name <<'Y'
nodes:
    -   id: HP:0001250
        label: PhenotypicFeature
        name: Seizure
    -   alt_names:
        - Fits
        id: MONDO:0007947
        label: Disease
        name: Seizure
links:
    -   key: has phenotype
        source: MONDO:0007947
        target: HP:0001250
Y
yfx ylist_noborrow <<'Y'
items:
  - id: HP:0001250
  - label: Marfan syndrome
    id: MONDO:0007947
  - id: HP:0001250
    note: x
  - name: Marfan syndrome
Y
yfx ylist_quoted <<'Y'
a:
  - id: HP:0001250
    label: "Seizure"
  - id: MONDO:0007947
    label: "Marfan syndrome"   # a note
  - id: HP:0000006
    label: 'Autosomal dominant inheritance'  # another
Y
yfx ylist_flow <<'Y'
a:
  - {id: HP:0001250, label: Marfan syndrome}
b: [MONDO:0007947]
Y
# From review: nothing is taken from ABOVE an id that opens a list item, and going up stops
# at the item's own first key. Each was right and untested; each is red on its planted fault.
yfx ylist_up_opener <<'Y'
items:
  - id: HP:0001250
    label: Seizure
  - id: MONDO:0007947
Y
yfx ylist_up_firstkey <<'Y'
items:
  - label: Seizure
  - name: x
    id: MONDO:0007947
Y
yfx ylist_docs <<'Y'
id: HP:0001250
label: Seizure
---
id: MONDO:0007947
Y
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/ylist_up_opener"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "pairs=1" && has "${WORK}/out" "mismatch=0" && [ "$(yids "${WORK}/ylist.json")" = "2 1 1" ]; then
  ok "YAML list: an id that opens a list item takes no label from the item above it"
else bad "YAML list: an opening id borrowed the previous item's label (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/ylist_up_firstkey"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "pairs=0" && [ "$(yids "${WORK}/ylist.json")" = "1 0 1" ]; then
  ok "YAML list: going up from an id stops at its own item's first key"
else bad "YAML list: an id reached past its item's first key for a label (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/ylist_docs"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "pairs=1" && has "${WORK}/out" "mismatch=0" && [ "$(yids "${WORK}/ylist.json")" = "2 1 1" ]; then
  ok "YAML list: a label is not borrowed across a YAML document separator"
else bad "YAML list: a label crossed a --- separator (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/ylist_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=2 " && has "${WORK}/out" "pairs=2" && [ "$(yids "${WORK}/ylist.json")" = "2 2 0" ]; then
  ok "YAML list: YAML list items (- id: / label:) are read -> ok=2 pairs=2, both counted as paired"
else bad "YAML list: YAML list items should read ok=2 pairs=2 (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi
expect 1 ylist_bad "YAML list: YAML list items with swapped labels -> both reported (mismatch=2)" "mismatch=2" "written='Marfan syndrome'" "written='Seizure'"
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/ylist_name"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "ok=1 " && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "label deferred to name: 2" \
   && has "${WORK}/out" "unlabelled ids : 2 distinct identifiers in YAML with no label beside them" && [ "$(yids "${WORK}/ylist.json")" = "4 2 2" ]; then
  ok "YAML list: list item with a category label and a name -> the name is judged; an id after a nested list is still read; link ends are counted NOT checked"
else bad "YAML list: list item name-over-label should be ok=1 mismatch=1, 4 occurrences 2 unchecked (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/ylist_noborrow"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1 " && has "${WORK}/out" "pairs=1" && [ "$(yids "${WORK}/ylist.json")" = "3 1 2" ]; then
  ok "YAML list: a list item does not borrow the next item's label or name; a label on the dash line above its id is read"
else bad "YAML list: a list item borrowed a neighbour's label, or lost its own (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi
expect 0 ylist_quoted "YAML list: a double-quoted \\u escape is decoded, and a comment after a quoted value is not part of it" "ok=3 " "mismatch=0"
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/ylist_flow"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "unlabelled ids : 2 distinct identifiers in YAML" && [ "$(yids "${WORK}/ylist.json")" = "2 0 2" ]; then
  ok "YAML list: a YAML shape the reader does not know (flow mapping, bare list) is counted and printed as NOT checked, not dropped"
else bad "YAML list: unread YAML identifiers must be counted (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi
# ── the YAML reader: document markers, escapes, continued values, .YAML ──────
# Fixtures are synthetic. In the *_cross cases the label after the marker is
# wrong for, or right for, the id before it: either way it must not be read.
yfx yd_cross <<'Y'
id: HP:0001250
--- # note
label: Seizure
---
id: HP:0001250
--- !tag
label: Marfan syndrome
---
id: HP:0001250
... # end
label: Seizure
Y
yfx yd_up <<'Y'
label: Seizure
--- !tag
id: HP:0001250
Y
yfx yd_ok <<'Y'
id: HP:0001250
label: Seizure
--- # note
id: MONDO:0007947
label: Marfan syndrome
--- !tag
id: HP:0000006
label: Autosomal dominant inheritance
Y
yfx yd_bad <<'Y'
--- # note
id: HP:0001250
label: Marfan syndrome
Y
# `---x` is a key, not a marker: the mapping goes on, and the label is read.
yfx yd_dashkey <<'Y'
id: HP:0001250
---x: 1
label: Marfan syndrome
Y
# A YAML block quoted in .rst is indented, and its marker still separates.
mkdir -p "${WORK}/yd_rst"
cat > "${WORK}/yd_rst/p.rst" <<'Y'
.. code-block:: yaml

    id: HP:0001250
    --- # note
    label: Seizure
Y
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/yd_cross"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "pairs=0" && [ "$(yids "${WORK}/ylist.json")" = "3 0 3" ]; then
  ok "YAML marker: no label is read across '--- # note', '--- !tag' or '... # end'"
else bad "YAML marker: a label crossed a document marker (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi
expect 3 yd_up      "YAML marker: going up from an id stops at '--- !tag'" "pairs=0"
expect 0 yd_ok      "YAML marker: each document keeps its own pair -> ok=3" "ok=3 " "pairs=3"
expect 1 yd_bad     "YAML marker: a wrong label after '--- # note' is still read -> MISMATCH" "mismatch=1"
expect 1 yd_dashkey "YAML marker: '---x:' is a key, not a marker; the wrong label past it is read -> MISMATCH" "mismatch=1"
expect 3 yd_rst     "YAML marker: an indented marker in a .rst YAML block still separates" "pairs=0"

# Every escape inside the right name: left as written, each would add a letter
# to the name and read MISMATCH.
yfx ye_ok <<'Y'
a:
  - id: HP:0001250
    label: "\aSei\bzure\e"
  - id: MONDO:0007947
    label: "\fMarfan\Nsyndrome\v"
  - id: HP:0000006
    label: "Autosomal\Ldominant\Pinheritance\_"
  - id: NCIT:C51899
    label: "Radical\	Cystoprostatectomy"
Y
# The wrong name, so the report prints what was decoded, code point by code point.
yfx ye_bad <<'Y'
id: HP:0001250
label: "Marfan\a\b\e\f\v\N\_\L\P\	syndrome"
Y
expect 0 ye_ok  "YAML escapes: \\a \\b \\e \\f \\v \\N \\L \\P \\_ and backslash-tab inside the right name -> ok=4" "ok=4 " "pairs=4"
expect 1 ye_bad "YAML escapes: each is decoded to its own character; the wrong name is still a MISMATCH" \
  "mismatch=1" "written='Marfan\\x07\\x08\\x1b\\x0c\\x0b\\x85\\xa0\\u2028\\u2029\\tsyndrome'"

# A double-quoted value that goes on over the next lines.
yfx yc_ok <<'Y'
a:
  - id: HP:0001250
    label: "
      Seizure"
  - id: MONDO:0007947
    label: "Marfan
      syndrome", # a note
  - id: NCIT:C51899
    label: "Radical Cysto\
      prostatectomy"   # joined inside a word
  - id: HP:0000006
    label: "Autosomal dominant

      inheritance"
  - id: HP:0001250
    label: Disease
    name: "Epileptic
      seizure"
Y
# The first line ALONE is the right name. Reading only that line said OK.
yfx yc_first <<'Y'
id: HP:0001250
label: "Seizure
  disorder of an invented kind"
Y
# Folding, to the character. printf, so that trailing blanks are visible here:
# blanks before a break are dropped, unless a backslash keeps them.
mkdir -p "${WORK}/yc_fold"
printf '%s\n' 'id: HP:0001250' 'label: "Marfan   	' '    syndrome of\' '    ten  \' '    more\ ' '    here' '' '    end"' \
  > "${WORK}/yc_fold/p.yaml"
# No closing quote that YAML would accept: each pair is UNRESOLVED, never OK.
yfx yc_unread <<'Y'
a:
  - id: HP:0001250
    label: "Seizure
  - id: HP:0001250
    label: "Seizure
      " and more
  - id: HP:0001250
    label: "Seizure
    other: x"
  - id: MONDO:0007947
    label: "Marfan syndrome"
  - label: "Seizure
    id: HP:0001250
  - id: MONDO:0007947
    label: Disease
    name: "Marfan syndrome
  - id: HP:0001250
    label: "Seizure
Y
expect 0 yc_ok    "YAML continued value: read to its closing quote (fold, escaped break, empty line, name) -> ok=4 synonym=1" "ok=4 " "synonym=1" "pairs=5" "label deferred to name: 1"
expect 1 yc_first "YAML continued value: a right first line is not the value -> MISMATCH on the whole" \
  "mismatch=1" "written='Seizure disorder of an invented kind'"
expect 1 yc_fold  "YAML continued value: folded as YAML folds it" \
  "written='Marfan syndrome often  more  here\\nend'"
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/yc_unread"; rc=$?
if [ $rc -eq 4 ] && has "${WORK}/out" "ok=1 " && has "${WORK}/out" "unresolved=6 " && has "${WORK}/out" "pairs=7" \
   && has "${WORK}/out" "reason=value-not-read" && hasnt "${WORK}/out" "written='Disease'" && [ "$(yids "${WORK}/ylist.json")" = "7 7 0" ]; then
  ok "YAML continued value: with no closing quote each pair is UNRESOLVED (exit 4), the category label is not judged in the name's place, and the next item is still read"
else bad "YAML continued value: an unclosed value was judged, or swallowed the next item (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi

# A wrong name the reader cannot read must not end OK. Each file holds one right
# pair and one such value: four rows found in review.
yn_case() {  # $1 dir, then the lines of the unreadable entry
  local d="$1"; shift
  mkdir -p "${WORK}/${d}"
  { printf '%s\n' 'a:' '  - id: MONDO:0007947' '    label: Marfan syndrome' '  - id: HP:0001250'
    printf '%s\n' "$@"; } > "${WORK}/${d}/p.yaml"
}
yn_case yn_keycol  '    label: "Totally wrong'    '    name"'
yn_case yn_drug    '    label: Drug' '    name: "Totally wrong' '    name"'
yn_case yn_noquote '    label: "Totally wrong name'
yn_case yn_after   '    label: "Seizure" of an invented kind'
yn_case yn_single  "    label: 'Seizure' of an invented kind"
yn_case yn_below   '    label: # a note'         '      Totally wrong name'
yn_case yn_next    '    label:'                  '      Totally wrong name'
yn_case yn_plain   '    label: Seizure'          '      of an invented kind'
yn_case yn_sqfold  "    label: 'Seizure"         "      of an invented kind'"
yn_case yn_block   '    label: >-'               '      Totally wrong name'
yn_case yn_pipe    '    label: |'                '      Totally wrong name'
for d in yn_keycol yn_drug yn_noquote yn_after yn_single yn_below yn_next yn_plain yn_sqfold yn_block yn_pipe; do
  expect 4 "$d" "YAML unreadable value (${d#yn_}): UNRESOLVED, exit 4, never OK" \
    "ok=1 " "unresolved=1 " "pairs=2" "reason=value-not-read" "VERDICT CANNOT-DETERMINE"
done

# Exercise both quote styles and a folded double quote at collection ends.
yfx yn_brace <<'Y'
id: HP:Imag99
label: "Zirli
  drift" }
Y
expect 1 yn_brace "YAML folded wrong name before }" "written='Zirli drift'" "mismatch=1"
for tail in '}' '},' ']' '],'; do
  yfx yn_close_ok <<Y
id: HP:Imag99
label: "Zirli bloom"$tail # end
Y
  yfx yn_close_bad <<Y
id: HP:Imag99
label: 'Zirli drift'$tail
Y
  expect 0 yn_close_ok "YAML right name before $tail" "ok=1 "
  expect 1 yn_close_bad "YAML wrong name before $tail" "written='Zirli drift'" "mismatch=1"
done

yfx yn_before <<'Y'
- label: "Zirli bloom
    with
    extra
    drift"
  id: HP:Imag99
Y
expect 1 yn_before "YAML folded label before id" "written='Zirli bloom with extra drift'" "mismatch=1"
yfx yn_before_unread <<'Y'
- label: Zirli bloom
    drift
  id: HP:Imag99
- label: |
    Zirli drift
  id: HP:Imag99
- label: 'Zirli bloom
    drift'
  id: HP:Imag99
Y
expect 4 yn_before_unread "YAML unreadable labels before id" "reason=value-not-read" "unresolved=3 " "ok=0 "
yfx yn_between <<'Y'
- id: HP:Imag99
  note: "Zirli
    bloom"
  label: Zirli drift
Y
expect 1 yn_between "YAML label after a two-line note" "written='Zirli drift'" "mismatch=1"

# A comment after a plain value is not part of it. Read as part of it, the first
# line here matched the whole name and said OK.
yfx yn_comment <<'Y'
id: HP:0000006
label: Autosomal # dominant inheritance
Y
yfx yn_comment_ok <<'Y'
a:
  - id: HP:0001250
    label: Seizure # a note
  - id: MONDO:0007947
    label: Marfan syndrome   # another, with a "quote"
Y
expect 1 yn_comment    "YAML comment after a plain value: the value ends before it -> MISMATCH" "mismatch=1" "written='Autosomal'"
expect 0 yn_comment_ok "YAML comment after a right plain value: OK" "ok=2 " "pairs=2"

# .YAML and .YML in any letter case. The names differ by more than case, for
# file systems that ignore it.
mkdir -p "${WORK}/yu_ok/build" "${WORK}/yu_bad"
printf '%s\n' 'id: HP:0001250' 'label: Seizure' > "${WORK}/yu_ok/a.YAML"
printf '%s\n' 'id: MONDO:0007947' 'label: Marfan syndrome' > "${WORK}/yu_ok/b.YML"
printf '%s\n' 'id: HP:0000006' 'label: Autosomal dominant inheritance' 'x: [HP:0001250]' > "${WORK}/yu_ok/c.Yaml"
printf '%s\n' 'id: HP:0001250' 'label: Seizure' > "${WORK}/yu_ok/build/d.YML"
printf '%s\n' 'id: HP:0001250' 'label: Marfan syndrome' > "${WORK}/yu_bad/e.YAML"
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/yu_ok"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=3 " && has "${WORK}/out" "files read     : 3" && has "${WORK}/out" "build (1)" \
   && [ "$(yids "${WORK}/ylist.json")" = "4 3 1" ]; then
  ok "YAML upper case: .YAML, .YML and .Yaml are scanned, their unread ids counted, and one in a skipped dir named"
else bad "YAML upper case: an upper-case YAML file was not scanned (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi
expect 1 yu_bad "YAML upper case: a wrong label in a .YAML file -> MISMATCH" "mismatch=1" "e.YAML"
# A file named on the command line is read whatever it is called; it must be counted too.
run_tool --offline-map "${MAP}" --json "${WORK}/ylist.json" "${WORK}/yu_ok/c.Yaml"; rc=$?
if [ $rc -eq 0 ] && [ "$(yids "${WORK}/ylist.json")" = "2 1 1" ]; then
  ok "YAML upper case: a .Yaml file named directly has its unread ids counted"
else bad "YAML upper case: ids in a directly named .Yaml file were not counted (got exit ${rc}, yaml_ids $(yids "${WORK}/ylist.json"))" "${WORK}/out"; fi

# The README's own YAML sample, run exactly as printed. It once carried a
# comment after an unquoted id, which the reader takes as part of the value:
# a stranger who copied the sample was told it held no pairs.
README_MD=""
for c in "${HERE}/README.md" "${HERE}/../../artifacts/validator-release/README.md"; do
  if [ -f "$c" ]; then README_MD="$c"; break; fi
done
if [ -n "${README_MD}" ]; then
  mkdir -p "${WORK}/readme_yaml"
  awk '/^### YAML$/{s=1} s&&/^```yaml$/{f=1;next} f&&/^```$/{exit} f' "${README_MD}" > "${WORK}/readme_yaml/p.yaml"
  run_tool --offline-map "${MAP}" "${WORK}/readme_yaml"; rc=$?
  if [ -s "${WORK}/readme_yaml/p.yaml" ] && [ $rc -eq 0 ] && has "${WORK}/out" "ok=3 " && has "${WORK}/out" "pairs=3"; then
    ok "README: the YAML sample, as printed, reads ok=3 pairs=3"
  else bad "README: the YAML sample as printed should read ok=3 pairs=3 (got exit ${rc})" "${WORK}/out"; fi
else
  bad "README: README.md not found beside the selftest, so its YAML sample was not run" "${WORK}/out"
fi


# Reader regression cases. Count repeated uses independently of deduplicated rows.
printf 'HP:9977133\tZirli bloom\n' >> "${MAP}"
reader_case() { # fixture, reader, exit, paired, unchecked, expected output...
  local file="$1" reader="$2" want="$3" pairs="$4" unchecked="$5"
  shift 5
  cat > "${WORK}/$file"
  run_tool --no-network --offline-map "${MAP}" --json "${WORK}/reader.json" "${WORK}/$file"
  local rc=$? needle
  for needle in "$@"; do
    if [[ "$needle" == !* ]]; then
      hasnt "${WORK}/out" "${needle#!}" || { bad "$file unexpected $needle" "${WORK}/out"; return; }
      continue
    fi
    has "${WORK}/out" "$needle" || { bad "$file missing $needle" "${WORK}/out"; return; }
  done
  if [ "$rc" -eq "$want" ] && python3 - "${WORK}/reader.json" "${WORK}/out" "$reader" "$pairs" "$unchecked" "${WORK}/$file" <<'PY'
import json, re, sys
report, output, reader, paired, unchecked, source = sys.argv[1:]
data = json.load(open(report))
counts = data[reader + "_ids"]
if source.endswith("/escapes.obo"):
    assert [row["written"] for row in data["rows"]] == ["dew!\nblue {mist}"]
if source.endswith("/quoted_apostrophe.yaml"):
    assert [row["written"] for row in data["rows"]] == ["Kivo's mist"]
truth = len(re.findall(r"HP:0001250|(?:HP|hp|go|so):9977133|(?:HP|hp|chebi):42|X:[1-9]|R:51", open(source).read()))
if source.endswith("/adjacent.py"):
    truth += 1  # HP:9977133 split across the comment
m = re.search(r"unlabelled ids : (\d+) distinct.*?(?:\[(\d+) occurrences\])?\n", open(output).read())
header = int(m[2] or m[1]) if m else 0
sys.exit(not (counts["occurrences"] == truth == int(paired) + int(unchecked)
              and counts["paired"] == int(paired) and counts["unchecked"] == header == int(unchecked)))
PY
  then ok "reader verdict and accounting $file"
  else bad "reader verdict or accounting $file" "${WORK}/out"; fi
}
# Code reader cases
reader_case comparison-split.java java 1 1 0 "comparison-split.java:1" "Fits" <<'C'
if (n < of("HP:0001250",
           "Fi" + "ts").size() && m > (k)) {}
C
reader_case comparison-if.java java 1 1 0 "Fits" <<'C'
if (n < of("HP:0001250", "Fits").size() && m > (k)) {}
C
reader_case comparison-return.java java 1 1 0 "Fits" <<'C'
return n < of("HP:0001250", "Fits").size() || m > (k);
C
reader_case comparison-args.java java 1 1 0 "Fits" <<'C'
g(a < x, of("HP:0001250", "Fits"), b > (c));
C
reader_case comparison-lines.kt kt 1 1 0 "comparison-lines.kt:2" <<'C'
i < n
of("HP:0001250", "Fits")
m > (k)
C
reader_case comparison-when.kt kt 1 1 0 "Fits" <<'C'
when { n < of("HP:0001250", "Fits").size -> (1) }
C
for ext in java kt; do
  reader_case "two-terms.$ext" "$ext" 1 2 0 "ok=1 " "mismatch=1 " <<'C'
b.setId("HP:0001250").setLabel("Fits").setId("HP:9977133").setLabel("Zirli bloom")
C
  reader_case "call-edge.$ext" "$ext" 3 0 1 <<'C'
/* of("HP:0001250", "*/ + /*") */
C
done
reader_case call-edge.py py 3 0 1 <<'C'
x = 'of("HP:0001250", "' + '")'
C
reader_case nested-template.kt kt 1 1 0 'Fits $kind' <<'C'
val label = "${of("HP:0001250", "Fits $kind")}"
C
reader_case multiline-chain.java java 1 2 0 "multiline-chain.java:1" "ok=1 " <<'C'
b.setId("HP:0001250")
 .setLabel("Fits").setId("HP:9977133")
 .setLabel("Zirli bloom");
C
reader_case setter.py py 1 1 0 "Fits" <<'C'
b.setId("HP:0001250").setLabel("Fits")
C
reader_case pattern.py py 1 1 0 "pattern.py:2" "Fits" <<'C'
match x:
    case ("HP:0001250", "Fits"):
        pass
C
reader_case first.py py 1 3 0 "first.py:1" "mismatch=1 " <<'C'
of("HP:0001250", "Fits")
of("HP:0001250", "Fits")
of("HP:0001250", "Fits")
C
reader_case physical.py py 1 1 0 "physical.py:2" <<'C'
a = """line\nline
OntologyClass("HP:0001250", "Fits")
more
"""
C
for ext in java kt; do
  reader_case "setter-name.$ext" "$ext" 1 1 0 "Fits" "!label deferred to name: 1" <<'C'
b.setId("HP:0001250").setLabel("Fits").setName("Seizure")
C
done
reader_case embedded.java java 1 1 0 "embedded.java:3" <<'C'
String example = """
    {
      "id": "HP:0001250",
      "label": "Fits"
    }
    """;
C
reader_case embedded.kt kt 1 1 0 "embedded.kt:2" <<'C'
val example = """
    id: "HP:0001250"
    label: "Fits"
"""
C
reader_case embedded.py py 1 1 0 "embedded.py:3" <<'C'
é = """
example:
  id: "HP:0001250"
  label: "Fits"
"""
C
reader_case docstring.py py 1 1 0 "docstring.py:3" <<'C'
def f():
    """
    OntologyClass("HP:0001250", "Fits")
    """
C
reader_case edges.py py 3 0 3 <<'C'
a = ("id: HP:0001250\n" "label: Fits")
b = """id: HP:0001250
"""
# label: Fits
# id: HP:0001250
# label: Fits
C
for ext in java kt; do
  reader_case "edges.$ext" "$ext" 3 0 3 <<'C'
consume("id: HP:0001250\n" + "label: Fits");
// id: HP:0001250
// label: Fits
/* id: HP:0001250 */
/* label: Fits */
C
  reader_case "comment.$ext" "$ext" 1 1 0 "comment.$ext:2" <<'C'
/*
 id: "HP:0001250"
 label: "Fits"
 */
C
done
reader_case generic.java java 1 3 0 "mismatch=3 " <<'C'
new Pair<>("HP:0001250", "Fits");
new SimpleEntry<String, String>("HP:0001250", "Spasms");
new Pair<Map<String, List<String>>, String>("HP:0001250", "Mist");
C
reader_case generic.kt kt 1 1 0 "mismatch=1 " <<'C'
Term<String>("HP:0001250", "Fits")
C
for ext in java kt; do
  reader_case "comparison.$ext" "$ext" 3 0 1 <<'C'
a < b && c > d;
track("HP:0001250", a < b, "Fits");
C
done
reader_case name.py py 1 1 0 "mismatch=1 " "Fits" "label deferred to name: 1" <<'C'
{"id": "HP:0001250", "label": "Seizure", "name": "Fits"}
C
reader_case category.py py 0 1 0 "ok=1 " "label deferred to name: 1" <<'C'
{"id": "HP:0001250", "label": "Phenotype", "name": "Seizure"}
C
reader_case category.kt kt 0 2 0 "label deferred to name: 2" <<'C'
Node(id="HP:0001250", label="Phenotype", name="Seizure")
term { id="HP:0001250"; label="Phenotype"; name="Seizure" }
C
for ext in java kt py proto rst; do
  reader_case "sites.$ext" "$ext" 0 1 2 "ok=1 " "NOT checked [2 occurrences]" <<'C'
ontologyClass("HP:9977133", "Zirli bloom")
bare("HP:9977133")
bare("HP:9977133")
C
done
reader_case distinct.json json 1 1 2 "distinct.json:2" "mismatch=1 " <<'C'
[{"id":"HP:9977133", "name":"Zirli drift"},
 {"id":"HP:9977133", "label":"Zirli mist"},
 {"id":"HP:9977133", "child":{"label":"Zirli mist"}}]
C
python3 - > "$WORK/deep-input" <<'PY'
print('[' * 1200 + '{')
print('  "id": "HP:0001250",')
print('  "label": "Fits"')
print('}' + ']' * 1200)
PY
reader_case deep.json json 1 1 0 "nesting too deep, using line patterns" "deep.json:2" "Fits" "!Traceback" < "$WORK/deep-input"
reader_case damaged.json json 1 1 1 "damaged.json:" "cannot parse JSON" <<'C'
[{"id":"HP:9977133","label":"Zirli mist"}, ontologyClass("HP:9977133", "Zirli mist")
C
reader_case trailing.json json 1 1 0 "trailing.json:2" "using line patterns" <<'C'
{
  "id": "HP:0001250",
  "label": "Fits",
}
C
reader_case documents.json json 1 2 0 "documents.json:6" "ok=1 " "using line patterns" <<'C'
{
  "id": "HP:0001250",
  "label": "Seizure"
}
{
  "id": "HP:0001250",
  "label": "Fits"
}
C
for ext in java kt; do
  reader_case "stray.$ext" "$ext" 1 2 0 "stray.$ext:2" "ok=1 " "using line patterns" <<'C'
ontologyClass("HP:0001250", "Seizure");
newTerm("HP:0001250", "Fits");
}
C
done
reader_case duplicate-label.json json 1 1 0 "Fits" <<'C'
{"id":"HP:0001250","label":"Seizure","label":"Fits"}
C
reader_case duplicate.json json 1 1 1 "duplicate.json:2" "Fits" <<'C'
{"id":"HP:9977133",
 "id":"HP:0001250","label":"Fits"}
C
reader_case nonstring.json json 4 1 0 "value-not-read" <<'C'
{"id":"HP:9977133","label":["Zirli bloom"]}
C
# 1.5.0 reported these multiline values as unread source fragments.
reader_case expressions.py py 1 2 0 "ok=1 " "mismatch=1 " "unresolved=0 " <<'C'
a = {"child": 1,
     "id": "HP:0001250",
     "label": "Sei" + "zure"}
b = {"child": 1,
     "id": "HP:0001250",
     "label": 'Fi' 'ts',  # trailing comment
}
C
reader_case objects.py py 1 4 0 "ok=1 " "mismatch=3 " <<'C'
é = {"id": "HP:9977133", "label": "Zirli drift"}
outer = {"label": "Zirli " "bloom", "child": Node(
    id='HP:9977133', label='Zirli' + ' fog'), "id": 'HP:9977133'}
api.ontologyClass('HP:9977133',
                  "Zirli " + "haze")
C
reader_case computed-key.py py 1 1 0 "Fits" <<'C'
d = {KEY: 1, "id": "HP:0001250", "label": "Fits"}
C
reader_case number-key.py py 1 1 0 "Fits" <<'C'
d = {1: "x", "id": "HP:0001250", "label": "Fits"}
C
reader_case spread.py py 1 1 0 "mismatch=1 " <<'C'
d = {**base, "id": "HP:0001250", "label": "Fits"}
C
reader_case repeated.py py 1 1 0 "Fits" "label deferred to name: 1" <<'C'
d = {"id":"HP:0001250", "name":"Seizure", "label":"Phenotype", "name":"Fits"}
C
reader_case repeated.json json 1 1 0 "Fits" "label deferred to name: 1" <<'C'
{"id":"HP:0001250", "name":"Seizure", "label":"Phenotype", "name":"Fits"}
C
reader_case separate.py py 1 2 4 "mismatch=2 " <<'C'
a = [{'id': 'HP:9977133'}, {'label': 'Zirli mist'}]
b = Node(id='HP:9977133', child=Node(label='Zirli mist'))
c = track("HP:9977133", "Zirli mist", flag)
e = {"id":"HP:9977133", "label":"Zirli mist", "label":"Zirli bloom"}
s = 'ontologyClass("HP:9977133", "Zirli mist")'
# ontologyClass("HP:9977133", "Zirli fog")
C
reader_case template.py py 4 3 0 "unresolved=3 " "value-not-read" <<'C'
a = {"id":"HP:9977133", "label": "Zirli " + kind + " fog"}
b = Node(label=f'Zirli {kind}', id='HP:9977133')
c = ontologyClass('HP:9977133', 'Zirli %s' % kind)
C
reader_case legacy.py py 1 1 1 "legacy.py:" "using line patterns" "mismatch=1 " <<'C'
print ontologyClass("HP:9977133", "Zirli mist")
print "HP:9977133"
C
reader_case issue.java java 1 2 1 "ok=1 " "mismatch=1 " <<'C'
x.setId("HP:42"); y.setId("HP:9977133").setLabel("Zirli bloom"); ontologyClass("HP:9977133",
 "Zirli mist");
C
for ext in java kt; do
  reader_case "calls.$ext" "$ext" 1 4 0 "ok=1 " "mismatch=3 " <<'C'
ontologyClass(/* ] " */ "HP:9977133", // ("label")
    "Zirli" + " \u0062loom");
a.setLabel("Zirli " + "mist").setOther('"').setId("HP:9977133");
b.setId("HP:9977133")
 .setChild(c.setId("HP:9977133").setLabel("Zirli snow"))
 /* " }) */ .setLabel("Zirli \"mist\"");
C
  reader_case "boundary.$ext" "$ext" 1 3 5 "mismatch=2 " <<'C'
a.setId("HP:9977133"); b.setLabel("Zirli mist");
a.setId("HP:9977133").build().setLabel("Zirli mist");
a.setId("HP:9977133").setChild(b.setLabel("Zirli mist"));
a.setId("HP:9977133").setLabel("Zirli mist").setId("HP:42");
track("HP:9977133", "Zirli mist", flag);
consume("ontologyClass(\"HP:9977133\", \"Zirli mist\")");
// ontologyClass("HP:9977133", "Zirli fog")
C
  reader_case "dynamic.$ext" "$ext" 4 2 0 "unresolved=2 " "value-not-read" <<'C'
a.setId("HP:9977133").setLabel("Zirli " + color + " bloom");
ontologyClass("HP:9977133", format("Zirli %s", kind));
C
  reader_case "block.$ext" "$ext" 1 2 0 "ok=1 " "block.$ext:2" <<'C'
consume("""
    ontologyClass("HP:9977133", "Zirli mist")
    """);
ontologyClass("HP:9977133", """
    Zirli bloom
    """);
C
done
reader_case named.kt kt 1 3 0 "ok=1 " "mismatch=2 " <<'C'
Node(label = "Zirli mist", child = Node(id = "HP:9977133", label = "Zirli bloom"),
    id = "HP:9977133")
term {
    id = "HP:9977133"
    child { label = "Zirli bloom" }
    label = "Zirli " + "haze"
}
C
reader_case separate.kt kt 3 0 5 <<'C'
Node(id = "HP:9977133", child = Node(label = "Zirli mist"))
term { id = "HP:9977133" }; term { label = "Zirli mist" }
term { id = "HP:9977133"; child { label = "Zirli mist" } }
term { id = "HP:9977133"; id = "HP:42"; label = "Zirli mist" }
C
reader_case computed.kt kt 4 2 0 "unresolved=2 " <<'C'
term { label = """Zirli $color"""; id = "HP:9977133" }
Node(id = "HP:9977133", label = "Zirli ${format("}")}")
C
for ext in py java kt; do
  reader_case "decoded.$ext" "$ext" 0 1 0 "ok=1 " <<'C'
g("HP:0001250", "\u0053eizure");
C
  reader_case "general.$ext" "$ext" 1 2 0 "ok=1 " "mismatch=1 " <<'C'
names.put("HP:9977133", "Zirli mist");
g("HP:9977133", "Zirli " + "bloom");
C
  reader_case "computed-call.$ext" "$ext" 4 2 6 "unresolved=2 " "value-not-read" <<'C'
ontologyClass("HP:9977133", "Zirli " + kind);
makeTerm("HP:9977133", format("Zirli %s", kind));
makeTerm("HP:9977133", List.of("HP:42"));
makeTerm("HP:9977133", kind);
makeTerm("HP:9977133", 5);
makeTerm("HP:9977133", "  " + kind);
track("HP:9977133", "Zirli " + kind);
C
done
# The identifier comes into being only after joining or decoding.
for ext in py java kt json; do
  if [ "$ext" = json ]; then
    printf '%s\n' '{"id":"HP\u003a9977133","label":"Zirli bloom"}' > "$WORK/split.json"
  else
    printf '%s\n' 'g("HP:" + "9977133", "Zirli \u0062loom")' > "$WORK/split.$ext"
  fi
  run_tool --offline-map "$MAP" --json "$WORK/split.report" "$WORK/split.$ext"
  if [ $? -eq 0 ] && python3 - "$WORK/split.report" "$ext" <<'PYTHON'
import json, sys
data = json.load(open(sys.argv[1]))
assert data[sys.argv[2] + "_ids"] == dict(occurrences=1, paired=1, unchecked=0)
assert [(r["written"], r["verdict"]) for r in data["rows"]] == [("Zirli bloom", "OK")]
PYTHON
  then ok "decoded strings in $ext"
  else bad "decoded strings in $ext" "$WORK/out"; fi
done
run_tool --offline-map "$MAP" --tolerate-unresolved "$WORK/template.py" "$WORK/computed.kt" "$WORK/dynamic.java"
if [ $? -eq 4 ] && has "$WORK/out" "unresolved=7 "; then
  ok "tolerance cannot excuse computed labels"
else bad "tolerance for computed labels" "$WORK/out"; fi
reader_case branches.kt kt 3 0 1 <<'C'
term {
    if (flag)
        id = "HP:9977133"
    else
        label = "Zirli mist"
}
C
reader_case adjacent.py py 0 1 1 "ok=1 " <<'C'
node = Node(id=("HP:"  # HP:42
                "9977133"), label="Zirli bloom")
C
# End code reader cases
if [ ! -f "$HERE/code-reader-fuzz.py" ]; then
  echo "  NOT RUN  generated code reader cases (generator absent)"
elif (cd "$WORK" && python3 "$HERE/code-reader-fuzz.py" "$TOOL" --cases 50) > "$WORK/fuzz.out" 2>&1; then
  ok "code readers agree with the plan for 300 generated files"
else bad "generated code reader cases" "$WORK/fuzz.out"; fi
printf 'X:1\tdessert biome\nX:2\tmist biome\nX:3\tlinks to\n' >> "$MAP"
original_map="$MAP"
MAP="$WORK/relations.tsv"
printf 'X:1\twet mist\nX:2\twater\nR:51\thas part\nX:4\tpart of speech\n' > "$MAP"
reader_case relations.obo obo 0 4 2 "ok=3 " <<'O'
[Term]
id: X:1
name: wet mist
relationship: R:51 X:2 ! has part water
intersection_of: R:51 X:2 ! has part water

[Typedef]
id: R:51
name: has part
O
reader_case wrong-target.obo obo 1 4 2 "mismatch=1" "ok=2 " "written='fog'" <<'O'
[Term]
id: X:1
name: wet mist
relationship: R:51 X:2 ! has part fog
intersection_of: R:51 X:2 ! has part fog

[Typedef]
id: R:51
name: has part
O
reader_case unknown-relation.obo obo 3 0 3 "EMPTY SCAN" <<'O'
relationship: R:51 X:2 ! water
intersection_of: part_of X:2 ! water
O
reader_case short-word.obo obo 0 1 0 "ok=1 " <<'O'
relationship: part_of X:2 ! part of water
O
reader_case whole-name.obo obo 0 2 0 "ok=1 " <<'O'
relationship: part_of X:4 ! part of speech
[Term]
id: X:4
name: part of speech
O
reader_case old-style.obo obo 0 2 1 "ok=2 " <<'O'
[Typedef]
id: R:51
name: has part
relationship: R:51 X:2 ! water
O
printf 'X:5\tdew! blue {mist}\n' >> "$MAP"
reader_case qualifiers.obo obo 0 3 0 "ok=2 " <<'O'
is_a: X:2 {shade="blue ! } fog"} ! water
intersection_of: X:1 {shade="blue"} ! wet mist
relationship: has_part X:2 {shade="blue"} ! has part water
O
reader_case escapes.obo obo 0 2 0 "ok=1 " <<'O'
[Term]
id: X:5
name: dew\!\nblue \{mist\} {shade="blue"} ! ignored
is_a: X:5 ! dew\!\nblue \{mist\}
O
reader_case references.obo obo 0 5 0 "ok=1 " <<'O'
disjoint_from: X:2 ! water
union_of: X:2 ! water
equivalent_to: X:2 ! water
replaced_by: X:2 ! water
consider: X:2 ! water
O
reader_case metadata.obo obo 3 0 6 "EMPTY SCAN" <<'O'
property_value: R:51 X:2 ! has part water
property_value: X:2 ! water
xref: X:2 "water"
def: "X:2 ! water" []
synonym: "X:2 ! water" EXACT []
O
# Even malformed, unquoted metadata does not supply a term name.
reader_case unquoted-metadata.obo obo 3 0 2 "EMPTY SCAN" <<'O'
def: X:2 ! water
synonym: X:2 ! water
O
reader_case instance.obo obo 0 2 1 "ok=2 " <<'O'
[Instance]
id: X:1
name: wet mist
instance_of: X:2 ! water
alt_id: X:4
O
reader_case typedef.obo obo 1 1 0 "written='wrong part'" <<'O'
[Typedef]
id: R:51
name: wrong part
O
reader_case named-word.obo obo 0 1 0 "ok=1 " <<'O'
[Typedef]
id: holds
name: has part
relationship: holds X:2 ! has part water
O
for format in txt yaml md; do
  reader="$format"
  [ "$format" = md ] && reader=script
  reader_case "ambiguous.$format" "$reader" 3 0 4 "EMPTY SCAN" <<'O'
relationship: R:51 X:2 ! has part water
intersection_of: R:51 X:2 ! water
O
done
printf 'X:6\thas part water\nX:7\thas particle\n' >> "$MAP"
reader_case bare.obo obo 0 1 0 "ok=1 " <<'O'
X:2 ! water
O
reader_case header-comment.obo obo 0 1 0 "ok=1 " <<'O'
[Term] ! mist
id: X:2
name: water
O
reader_case compact.obo obo 0 1 0 "ok=1 " <<'O'
is_a: X:2! water
O
reader_case conflict.obo obo 1 2 2 "mismatch=1" <<'O'
[Typedef]
id: R:51
name: holds
[Typedef]
id: R:51
name: has part
relationship: R:51 X:2 ! has part water
O
reader_case known-whole.obo obo 0 3 1 "ok=2 " <<'O'
[Typedef]
id: R:51
name: has part
[Term]
id: X:6
name: has part water
relationship: R:51 X:6 ! has part water
O
reader_case escaped-prefix.obo obo 0 1 0 "ok=1 " <<'O'
[Typedef]
id: holds
name: has\! part
relationship: holds X:2 ! has\! part water
O
reader_case boundary.obo obo 0 2 1 "ok=2 " <<'O'
[Typedef]
id: R:51
name: has part
relationship: R:51 X:7 ! has particle
O
printf 'X:8\tGlint! bloom\n' >> "$MAP"
reader_case punctuation.obo obo 0 1 0 "ok=1 " <<'O'
[Term]
id: X:8
name:Glint! bloom
O
reader_case suffix.obo obo 0 1 0 "ok=1 " <<'O'
is_a: X:2 ! water {shade="mist"}
O
MAP="$original_map"
reader_case neighbour.tsv tsv 1 4 1 "unresolved=1" "reason=row-not-read" "mismatch=1" "ok=2 " "written='mist biome'" <<'T'
# X:2
object_label	subject_id	predicate_label	object_id	subject_label	predicate_id
"mist biome"	"X:1"	links to	X:2	mist biome	X:3
	X:1
T
reader_case unknown.tsv tsv 3 0 2 "EMPTY SCAN" <<'T'
left	right
X:1	X:2
T
reader_case quoted-note.tsv tsv 0 1 1 "ok=1 " <<'T'
note	label	id
"a	""b"""	dessert biome	X:1
		X:2
T
printf 'id\tlabel\r\nX:2\t"mist biome"\r\n' > "$WORK/crlf"
reader_case windows.tsv tsv 0 1 0 "ok=1 " < "$WORK/crlf"
reader_case stanza.obo obo 1 4 3 "ok=3 " "mismatch=1" "written='dessert biome'" <<'O'
[Term]
id: X:2
name: dessert biome
relationship: X:3 X:1 ! dessert biome {source="mist"}
[Term]
id: X:1
[Term]
name: mist biome
[Typedef]
id: X:3
name: links to
! X:1 ! ignored
[Term]
name: mist biome
id: X:2
O
reader_case bang.yaml yaml 0 1 1 "ok=1 " <<'Y'
- is_a: "X:1 ! dessert biome" # X:3 ! other
Y
reader_case bang.md script 3 0 2 "EMPTY SCAN" <<'M'
relationship: X:3 X:2 ! mist biome
M
reader_case bang.txt txt 1 1 1 "written='mist biome!'" <<'T'
X:1 ! mist biome! {shade="blue"}
X:2 !
T
reader_case lead_in.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
description: 'A place of the kind listed,
  for example Zirli bloom [HP:9977133]; or any other.'
Y
reader_case dessert.yaml yaml 1 1 0 "mismatch=1" "written='dessert biome'" <<'Y'
- value: "dessert biome [X:2]"
Y
reader_case scalars.yaml yaml 0 6 1 "ok=2 " <<'Y'
- dessert biome [X:1]
- 'mist biome [X:2]' # dessert biome [X:2]
- value: dessert biome [X:1];mist biome [X:2],dessert biome [X:1]
- note: |
    mist biome [X:2]
Y
reader_case cells.md script 0 5 5 "ok=2 " <<'M'
1. mist biome [X:2]
| dessert biome [X:1] |mist biome [X:2]|
dessert biome [X:1];mist biome [X:2]
See mist biome [X:2] in the glossary.
dessert biome [X:1](#fog)
[X:2 mist biome]
<!-- mist biome [X:2] -->
mist biome [X:2] and other things
M
reader_case synonym.md script 1 1 0 "written='mist [cloud] biome'" <<'M'
- mist [cloud] biome [X:1]
M
printf "X:4\tZïn, pale\nX:5\tKivo's mist\nX:6\tVéxi\n" >> "$MAP"
reader_case comma.yaml yaml 0 1 0 "ok=1 " <<'Y'
- Zïn, pale [X:4]
Y
reader_case comma.md script 0 2 0 "ok=2 " <<'M'
Zïn, pale [X:4] , mist biome [X:2]
M
reader_case missing.md script 3 0 1 "EMPTY SCAN" <<'M'
- [X:1]
M
reader_case prose.md script 3 0 1 "EMPTY SCAN" <<'M'
See mist biome [X:2]
M
reader_case quoted_apostrophe.yaml yaml 0 1 0 "ok=1 " <<'Y'
- 'Kivo''s mist [X:5]'
Y
reader_case accent.txt txt 1 1 0 "mismatch=1" <<'T'
X:6 ! Vöxi
T
reader_case short.md script 1 2 0 "mismatch=2" <<'M'
a [X:1];b [X:2]
M
reader_case mixed.md script 0 2 0 "ok=2 " <<'M'
X:1 ! dessert biome;mist biome [X:2]
M
reader_case comment.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
# dessert biome [X:1]
Y
reader_case fenced.md script 3 0 1 "EMPTY SCAN" <<'M'
~~~text
mist biome [X:2]
~~~
M
reader_case repeated.txt txt 0 2 0 "ok=2 " <<'T'
X:1 ! dessert biome, X:2 ! mist biome
T
reader_case fallback.obo obo 0 1 0 "ok=1 " <<'O'
[Term]
id: X:1 ! dessert biome
O
reader_case quoted_comment.tsv tsv 0 1 1 "ok=1 " <<'T'
# X:2	"
id	label
X:1	dessert biome
T
reader_case prose_comma.md script 0 1 0 "ok=1 " <<'M'
For example, mist biome [X:2]
M
reader_case inline.md script 3 0 2 "EMPTY SCAN" <<'M'
[X:1 ! dessert biome](#fog)
We observed mist biome [X:2].
M
reader_case stray.txt txt 3 0 1 "EMPTY SCAN" <<'T'
#X:1 ! dessert biome
T
reader_case table.md script 0 1 0 "ok=1 " <<'M'
| X:1 ! dessert biome | more |
M
reader_case decorated.yaml yaml 0 1 0 "ok=1 " <<'Y'
- value: "mist\u0020biome [X:2]"
Y
reader_case html_comment.md script 3 0 1 "EMPTY SCAN" <<'M'
<!-- X:1 ! dessert biome -->
M
reader_case multiline_comment.md script 3 0 1 "EMPTY SCAN" <<'M'
<!--
mist biome [X:2]
-->
M
reader_case trailing.txt txt 0 1 1 "ok=1 " <<'T'
X:1 ! dessert biome # X:2
T
reader_case competing.txt txt 3 0 2 "EMPTY SCAN" <<'T'
X:1 ! X:2 ! mist biome
T
reader_case bracket_link.md script 3 0 1 "EMPTY SCAN" <<'M'
mist biome [X:2](#fog)
M
reader_case disabled.txt txt 3 0 1 "EMPTY SCAN" <<'T'
// X:1 ! dessert biome
T
for tail in '}' '],'; do
  reader_case flow.yaml yaml 1 2 0 "written='Zirli drift'" "ok=1 " <<Y
control:
  id: HP:9977133
  label: Zirli bloom
node: {
  label: "Zirli drift",
  id: HP:9977133 $tail # end
Y
done
reader_case indentless.yaml yaml 1 3 1 "mismatch=2" "ok=1 " <<'Y'
- id: HP:9977133
  label: Zirli bloom
- id: HP:9977133
  synonyms:
  - value: Vexi dust
    label: Zirli bloom
  - value: Vexi mist
  label: Zirli drift
- label: Zirli frost
  synonyms:
  - value: Vexi mist
  id: HP:9977133
- id: HP:9977133
  synonyms:
  - label: Zirli bloom
- label: Zirli mist
Y

# A value written over several lines closes with `]` or `}` at the key's own
# column. That line ends the value, not the mapping.
reader_case multiline.yaml yaml 1 3 0 "mismatch=2" "ok=1 " <<'Y'
- id: HP:9977133
  label: Zirli bloom
- id: HP:9977133
  synonyms: [  # over several lines
    Vexi dust,
    Vexi mist
  ]
  label: Zirli drift
- label: Zirli frost
  meta: {
    a: 1
  }  # see [1]
  id: HP:9977133
Y

# The same when the first items stand on the opening line; brackets in quotes or
# in a comment do not count.
reader_case firstitems.yaml yaml 1 3 0 "mismatch=3" <<'Y'
- id: HP:9977133
  synonyms: [one, "two ]",
    three
  ]
  label: Zirli drift
- id: HP:9977133
  meta: {source: x,  # not }
    a: 1
  }
  label: Zirli frost
- label: Zirli dust
  synonyms: ['it''s [', other,
    more
  ]
  id: HP:9977133
Y

# A closer that opens the next collection still ends ours: nothing is borrowed.
reader_case reopened.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
nodes: [
{
  label: Zirli bloom
}, {
  id: HP:9977133
}
]
Y

# A closer with no opener among the peer lines ends our own mapping: the label
# after it belongs to the one outside.
reader_case closed.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
outer: {
  inner: {
  id: HP:9977133
  },
  label: Zirli bloom
}
Y

reader_case adjacent.yaml yaml 3 0 2 "EMPTY SCAN" <<'Y'
nodes: [
  {
  id: HP:9977133 },
  {
  label: Zirli bloom },
  {
  id: HP:9977133 }
]
Y

# Opener below the peer, closer at the peer column, and the reverse.
reader_case below.yaml yaml 1 1 0 "written='Zirli drift'" <<'Y'
- id: HP:9977133
  synonyms:
    [one, two,
     three
  ]
  label: Zirli drift
Y
reader_case thirdpeer.yaml yaml 1 1 0 "written='Zirli drift'" <<'Y'
- id: HP:9977133
  synonyms:
    [one, two,
     three
  ]
  extra: dust
  label: Zirli drift
Y
reader_case borrowed.yaml yaml 3 0 1 "EMPTY SCAN" "borrowed.yaml:3: the label nearest this id is not in its mapping" <<'Y'
outer: {
  inner: {
  id: HP:9977133,
  synonyms: [one,
    two]
  },
  label: Zirli bloom
}
Y
reader_case plain.yaml yaml 1 1 0 "written='Zirli frost'" <<'Y'
id: HP:9977133
note: see [1
label: Zirli frost
Y
reader_case apostrophe.yaml yaml 1 1 0 "written='Zirli frost'" <<'Y'
id: HP:9977133
note: don't
notes:
  [two
]
label: Zirli frost
Y
reader_case quotedpeer.yaml yaml 1 1 0 "written='Zirli drift'" <<'Y'
node: {
  id: HP:9977133,
  note: "one
  label: Zirli bloom
  two",
  label: Zirli drift
}
Y
reader_case dash.yaml yaml 1 1 0 "written='Zirli frost'" <<'Y'
id: HP:9977133
notes:
- [one,
  two
]
extra: dust
label: Zirli frost
Y
reader_case text.yaml yaml 1 2 0 "mismatch=2" <<'Y'
- id: HP:9977133
  note: |-
    [one
  label: Zirli drift
- id: HP:9977133
  note: >2-
    {two
  label: Zirli frost
Y
reader_case quotes.yaml yaml 1 2 0 "mismatch=2" <<'Y'
- id: HP:9977133
  note: "Vexi \"
    [one"
  label: Zirli drift
- id: HP:9977133
  note: ['it''s
    [two', "three ]", # [
    four
  ]
  label: Zirli frost
Y
reader_case nestedflow.yaml yaml 1 1 0 "written='Zirli drift'" <<'Y'
id: HP:9977133
notes: [one,{
label: Zirli bloom
},two]
label: Zirli drift
Y
reader_case flowend.yaml yaml 1 1 0 "written='Zirli drift'" <<'Y'
id: HP:9977133
notes: [one, # [
  two]
label: Zirli drift
Y
reader_case swapped.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
nodes: [
  {
  id: HP:9977133
    }, {
  label: Zirli bloom
  }
]
Y
reader_case indentedclose.yaml yaml 1 1 0 "written='Zirli drift'" <<'Y'
nodes: [{
  id: HP:9977133,
  label: Zirli drift
    }, {
  label: Zirli bloom
}]
Y
# Markdown has no yaml_ids accounting. Require both verdicts in each file.
prose_case() {
  local file="$1" rc
  cat > "${WORK}/$file"
  run_tool --no-network --offline-map "${MAP}" "${WORK}/$file"; rc=$?
  if [ "$rc" -eq 1 ] && has "${WORK}/out" "ok=1 " && has "${WORK}/out" "written='Zirli drift'"; then
    ok "reader sees both examples in $file"
  else bad "reader missed an example in $file (exit $rc)" "${WORK}/out"; fi
}
prose_case double.md <<'Y'
id: HP:9977133
label: Zirli bloom

"@
```yaml
id: HP:9977133
label: Zirli drift
```
"done"
Y
prose_case single.md <<'Y'
id: HP:9977133
label: Zirli bloom

' &
```yaml
id: HP:9977133
label: Zirli drift
```
That's
Y
prose_case table.md <<'Y'
id: HP:9977133
label: Zirli bloom

| # |

    id: HP:9977133
    label: Zirli drift
Y
reader_case example.yaml yaml 1 2 0 "ok=1 " "written='Zirli drift'" <<'Y'
control:
  id: HP:9977133
  label: Zirli bloom
example: |
  id: HP:9977133
  label: Zirli drift
Y
reader_case wrapquote.yaml yaml 1 2 0 "ok=1 " "written='Zirli drift'" '!legacy YAML' <<'Y'
- id: HP:9977133
  label: Zirli bloom
- id: HP:9977133
  note: Vexi
    'usual
  label: Zirli drift
  tail: That's
Y
reader_case wrapbracket.yaml yaml 1 2 0 "ok=1 " "written='Zirli drift'" '!legacy YAML' <<'Y'
- id: HP:9977133
  label: Zirli bloom
- id: HP:9977133
  note: Vexi

    [0, 1) apply
  label: Zirli drift
Y
# The value starts on the line below its key or dash and wraps at that same column.
reader_case wrapbelow.yaml yaml 1 4 0 "mismatch=4" '!legacy YAML' <<'Y'
- id: HP:9977133
  note:
    Vexi
    'usual
  label: Zirli drift
- id: HP:9977133
  note: # Vexi

    Vexi
    'dust
  label: Zirli frost
- id: HP:9977133
  notes:
  -
    Vexi
    [0, 1) apply
  - two
  label: Zirli dust
- id: HP:9977133
  child:
    note:
      Vexi
      "usual
  label: Zirli moss
  tail: That's
Y
# An anchor or a tag stands before the value: a quote, a block or a collection still opens.
reader_case property.yaml yaml 1 12 0 "mismatch=12" '!legacy YAML' '!not used' <<'Y'
- id: HP:9977133
  note: !!str |
    Vexi: "see
  label: Zirli drift
  tail: "one"
- id: HP:9977133
  note: &a !!str "see
    [one"
  label: Zirli frost
- id: HP:9977133
  note: &b
    Vexi
    'usual
  label: Zirli dust
- id: HP:9977133
  notes: !!seq [ &c "one ]", !<tag:x> two,
    *c ]
  label: Zirli moss
- id: HP:9977133
  notes:
  - &d >-
    That's
  label: Zirli fern
  tail: That's
- id: HP:9977133
  note:
    |
    Vexi: "see
  label: Zirli reed
  tail: "one"
- id: HP:9977133
  note: ! |
    Vexi: "see
  label: Zirli silt
  tail: "one"
- id: HP:9977133
  note: ! "see
    [one"
  label: Zirli loam
- id: HP:9977133
  notes:
  - |
   Vexi: "see
  label: Zirli peat
  tail: "one"
- id: HP:9977133
  note:
    !!str
    |
   Vexi: "see
  label: Zirli clay
  tail: "one"
- id: HP:9977133
  note:
    &e  # Vexi

    !!str
    Vexi
   'usual
  label: Zirli marl
- id: HP:9977133
  notes:
  -
    !!str
    |
   Vexi: "see
  label: Zirli chalk
  tail: "one"
Y
reader_case wrapflow.yaml yaml 1 1 0 "written='Zirli drift'" '!legacy YAML' <<'Y'
node: {
  id: HP:9977133,
  note: Vexi
  'usual, more: [
  "one ]", two],
  label: Zirli drift
}
Y
reader_case wraplist.yaml yaml 1 1 0 "written='Zirli drift'" '!legacy YAML' <<'Y'
id: HP:9977133
notes:
- Vexi
  [0, 1) apply
- [one,
  two
]
label: Zirli drift
Y
reader_case collections.yaml yaml 1 3 0 "mismatch=3" '!legacy YAML' <<'Y'
- id: HP:9977133
  note:
    [one,
     two
  ]
  label: Zirli drift
- id: HP:9977133
  note: # Vexi
    # Vexi
    [one,
     two
  ]
  label: Zirli frost
- id: HP:9977133
  note: [Vexi # end
    , [one,
       two]
  ]
  label: Zirli dust
Y
cat > "${WORK}/quiet.md" <<'Y'
if (a) { b() }
}
It's here
---
[one
---
Y
run_tool --no-network --offline-map "${MAP}" "${WORK}/quiet.md"; rc=$?
if [ "$rc" -eq 3 ] && hasnt "${WORK}/out" "legacy YAML"; then ok "no reader warning for prose without a record"
else bad "prose without a record warns (exit $rc)" "${WORK}/out"; fi
reader_case unfinished.yaml yaml 1 1 0 "unclosed flow collection" "legacy YAML sibling search" "mismatch=1" <<'Y'
id: HP:9977133
note:
  [one
label: Zirli drift
Y
reader_case stray.yaml yaml 1 1 0 "unexpected flow closer" "legacy YAML sibling search" "mismatch=1" <<'Y'
]
id: HP:9977133
label: Zirli drift
Y
reader_case reset.yaml yaml 1 1 0 "unclosed flow collection at document marker" "written='Zirli drift'" <<'Y'
unfinished: [
---
id: HP:9977133
note: see [1
label: Zirli drift
Y
reader_case tab.yaml yaml 1 1 0 "tab in indentation" "legacy YAML sibling search" "mismatch=1" <<'Y'
	# tab
id: HP:9977133
label: Zirli drift
Y
reader_case unclosed.yaml yaml 4 1 0 "unclosed quote" "legacy YAML sibling search" "reason=value-not-read" <<'Y'
id: HP:9977133
label: "Zirli bloom
Y

reader_case comment-pass.rs rust 1 1 0 "written='Zirli drift'" <<'R'
T { id: "HP:9977133", /* label: "Zirli bloom" */ label: "Zirli drift" }
R
reader_case comment-mismatch.rs rust 0 1 0 "ok=1 " <<'R'
T { id: "HP:9977133", /* label: "Zirli drift" */ label: "Zirli bloom" }
R
reader_case comment-missing.rs rust 3 0 1 "EMPTY SCAN" <<'R'
T { id: "HP:9977133" /* label: "Zirli drift" */ }
R
reader_case comment-example.rs rust 1 1 0 "written='Zirli drift'" <<'R'
// T { id: "HP:9977133", label: "Zirli drift" }
R
reader_case nested-owner.rs rust 3 0 1 "EMPTY SCAN" <<'R'
T { child: T { label: "Zirli bloom" },
id: "HP:9977133" }
R
reader_case sibling-owner.rs rust 1 1 0 "written='Zirli drift'" <<'R'
[T { label: "Zirli drift",
id: "HP:9977133" }, T { label: "Zirli bloom",
}]
R
reader_case doc-run.rs rust 1 1 0 "written='Zirli drift'" <<'R'
/// let t = T {
///     id: "HP:9977133",
///     label: "Zirli drift",
/// };
R
reader_case line-args.rs rust 1 1 0 "written='Zirli drift'" <<'R'
    // term("HP:9977133",
    //!      "Zirli drift");
R
reader_case star-args.rs rust 1 1 0 "written='Zirli drift'" <<'R'
/*
 * term("HP:9977133",
 *      "Zirli drift");
 */
R
reader_case trailing-alone.rs rust 3 0 1 "EMPTY SCAN" <<'R'
go(); // id: "HP:9977133",
// label: "Zirli drift",
R
reader_case split-run.rs rust 3 0 1 "EMPTY SCAN" <<'R'
// id: "HP:9977133",

// label: "Zirli drift",
R
reader_case odd-breaks.rs rust 1 1 0 "written='Zirli drift'" <<R
// form feed, U+2028, U+0085: $(printf 'a\014b\342\200\250  c\302\205d')
    id: "HP:9977133",
    label: "Zirli drift",
R
reader_case before-label.rs rust 1 1 0 "written='Zirli drift'" <<'R'
        id: "HP:9977133",
        /* note */ label: "Zirli drift",
R
reader_case before-id.rs rust 1 1 0 "written='Zirli drift'" <<'R'
        /* note */ id: "HP:9977133",
        label: "Zirli drift",
R
reader_case note-sibling.rs rust 1 1 1 "written='Zirli drift'" <<'R'
        id: "HP:9977133",
        /* note */ id: "HP:9977133",
        label: "Zirli drift",
R
reader_case doc-brace.rs rust 1 1 0 "written='Zirli drift'" <<'R'
/// T { id: "HP:9977133",
/// note: "}",
/// label: "Zirli drift" }
R
reader_case doc-message.rs rust 3 0 1 "EMPTY SCAN" <<'R'
// assert!(x == "HP:9977133",
//         "Zirli diagnostic");
R
reader_case doc-peer.rs rust 1 1 1 "written='Zirli drift'" <<'R'
// id: "HP:9977133",
// id: "HP:9977133",
// label: "Zirli drift",
R
reader_case doc-map.rs rust 1 1 0 "written='Zirli drift'" <<'R'
// hashmap!{ "HP:9977133" =>
// "Zirli drift" }
R
reader_case doc-note.rs rust 1 1 0 "written='Zirli drift'" <<'R'
/// id: "HP:9977133",
/// /* label: "Zirli bloom" */
/// label: "Zirli drift",
R
reader_case block-note.rs rust 1 1 0 "written='Zirli drift'" <<'R'
/*
 * id: "HP:9977133",
 * /* label: "Zirli bloom" */
 * label: "Zirli drift",
 */
R
reader_case doc-trailing.rs rust 1 1 0 "written='Zirli drift'" <<'R'
/// id: "HP:9977133", // label: "Zirli bloom"
/// label: "Zirli drift",
R
reader_case literals.rs rust 1 6 0 "mismatch=1" "written='Zirli drift'" <<'R'
let s = r#"end "#; pair("HP:9977133", "Zirli drift");
let c = '"'; pair("HP:9977133", "Zirli drift");
let t = "one
two"; pair("HP:9977133", "Zirli drift");
pair("HP:9977133", /* note */ "Zirli drift");
pair("HP:9977133", "Zirli dr\
  ift");
pair("HP:9977133", r#"Zirli drift"#);
R
reader_case shorthand.js script 3 0 0 "EMPTY SCAN" <<'J'
const x = { id, name: 'btn-x' };
const y = a ? b:1 : c;
J
reader_case mixed.rs rust 1 2 1 "ok=1 " "written='Zirli drift'" <<'R'
pair(r#"HP:9977133"#, "Zirli bloom");
hashmap!{ "HP:9977133" => "Zirli drift" };
let unused = "HP:9977133";
R

reader_case messages.rs rust 3 0 2 "EMPTY SCAN" <<'R'
assert_eq!(actual, "HP:9977133", "Zirli diagnostic");
assert!(actual == "HP:9977133", "Vexi diagnostic");
R
reader_case nested.rs rust 1 1 0 "written='Zirli drift'" <<'R'
assert_eq!(pair("HP:9977133", "Zirli drift"), expected, "Zirli bloom");
R
# assert_eq!'s first comma separates the two values compared; only a later one
# leads into the message.
reader_case compared.rs rust 1 2 0 "mismatch=2" "written='Zirli drift'" "written='Zirli frost'" <<'R'
assert_eq!(label_of("HP:9977133"), "Zirli drift");
assert_eq!(Some("HP:9977133"), Some("Zirli frost"), "Vexi diagnostic");
R
reader_case map.rs rust 1 2 1 "ok=1 " "written='Zirli drift'" <<'R'
hashmap!{ "HP:9977133" => "Zirli bloom", "HP:9977133" => "Zirli drift" };
match x { "HP:9977133" => "Vexi dust", _ => "" }
R
reader_case parse.rs rust 1 1 0 "written='Zirli drift'" <<'R'
pair("HP:9977133".parse().unwrap(), "Zirli drift");
R
reader_case wrapped.rs rust 1 1 0 "written='Zirli drift'" <<'R'
pair(String::from("HP:9977133").as_str(), "Zirli drift");
R
reader_case character.rs rust 1 1 0 "written='Zirli drift'" <<'R'
T { id: "HP:9977133", mark: '}', label: "Zirli drift" };
R
reader_case braces.rs rust 1 2 1 "written='Zirli drift'" "ok=1 " <<'R'
T { id: "HP:9977133", note: "}", label: "Zirli drift" };
T { note: "{", id: "HP:9977133", label: "Zirli {bloom}" };
T { id: "HP:9977133", note: "}" };
R

reader_case button.ts script 3 0 1 "EMPTY SCAN" <<'J'
const ui = { id: 'HP:9977133', name: 'btn-x' };
J
reader_case legacy.js script 3 0 1 "EMPTY SCAN" <<'J'
const codes = { 'HP:9977133': 'x', // legacy
};
J
reader_case names.ts script 1 4 0 "mismatch=4" "written='Vexi-blur'" "written='Zirli drift'" <<'J'
const terms = [
  { id: 'HP:9977133', name: 'Vexi-blur' },
  { id: 'HP:9977133', label: 'btn-x' },
  { id: 'HP:9977133', name: 'btn-y', label: 'Vexi mist' },
  { 'HP:9977133': 'Zirli drift', // legacy
  }
];
J
reader_case numbers.js script 3 0 3 "EMPTY SCAN" <<'J'
const a = { hp:1, go:2, so:2, hp:123456, go:12345678 };
const b = a ? b:1 : c;
const keep = ['hp:9977133', 'go:9977133', 'so:9977133'];
J

reader_case widths.ts script 4 1 2 "unresolved=1" <<'J'
const term = { id: 'hp:42', name: 'Zirli fog' };
const refs = ['HP:42', 'chebi:42'];
J

mkdir -p "${WORK}/components/build"
for ext in html vue svelte; do
  printf '%s\n' '<script>term("HP:9977133", "Zirli drift");</script>' > "${WORK}/components/page.$ext"
done
cp "${WORK}/components/page.html" "${WORK}/components/build/nested.HTML"
for mode in directory direct mixed; do
  case "$mode" in
    directory) set -- "${WORK}/components"; want=3; read_count=0 ;;
    direct) set -- "${WORK}/components/page.vue"; want=3; read_count=0 ;;
    mixed) set -- "${WORK}/components" "${WORK}/nested.rs"; want=1; read_count=1 ;;
  esac
  run_tool --offline-map "${MAP}" --json "${WORK}/skip.json" "$@"; rc=$?
  if [ "$rc" -eq "$want" ] && has "${WORK}/out" "files read     : $read_count" &&
     has "${WORK}/out" "skipped files" && python3 - "${WORK}/skip.json" "${WORK}/out" "$mode" <<'PY'
import json, sys
j = json.load(open(sys.argv[1]))
out = open(sys.argv[2]).read()
paths = ["page.vue"] if sys.argv[3] == "direct" else ["build/nested.HTML", "page.html", "page.svelte", "page.vue"]
sys.exit(not (sorted(j.get("skipped_files", [])) == paths and all(p in out for p in paths)
              and j["script_ids"]["occurrences"] == 0))
PY
  then ok "component skips $mode"
  else bad "component skips $mode" "${WORK}/out"; fi
done
# A folder of thousands of pages must not flood the report: ten paths, then a count.
mkdir -p "${WORK}/manypages"; for n in $(seq 10 34); do : > "${WORK}/manypages/p$n.html"; done
run_tool --offline-map "${MAP}" --json "${WORK}/many.json" "${WORK}/manypages"
if [ "$(grep -c 'p[0-9][0-9]\.html' "${WORK}/out")" -eq 10 ] && has "${WORK}/out" "and 15 more" \
   && [ "$(grep -o 'p[0-9][0-9]\.html' "${WORK}/many.json" | sort -u | wc -l)" -eq 25 ]; then
  ok "skipped pages: ten paths and a count in the text, all of them in the JSON"
else bad "skipped pages flood the text or are missing from the JSON" "${WORK}/out"; fi

# ── where a name starts: carried-on text, headings, notes, a byte order mark ──
# The names here are the real ones: "soil", "biome".
original_map="$MAP"
MAP="$WORK/shapes.tsv"
printf 'X:1\tsoil\nX:2\tbiome\nX:3\trhizosphere\nX:4\topen temperate forest biome\nX:5\tmitochondrion\nX:6\tcell\nX:7\tgarden\nX:8\tkettle\n' > "$MAP"
# A line that carries on an earlier scalar or paragraph gives no name of its own.
reader_case carried.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
description: The sample was taken
  in biome [X:2].
Y
reader_case carried-folded.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
description: >
  The sample was taken
  in biome [X:2].
Y
reader_case carried-literal.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
- note: |
    The sample was taken
    in biome [X:2].
Y
reader_case carried-item.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
- open temperate forest
  biome [X:4].
Y
reader_case carried-quoted.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
description: "The sample was taken
  in biome [X:2]."
Y
# After a separator on the same line a name begins again.
reader_case carried-separator.yaml yaml 0 1 0 "ok=1 " <<'Y'
description: The sample was taken
  in the garden; biome [X:2]
Y
reader_case below-key.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
description:
  Samples of the
  rich soil [X:1].
Y
reader_case first-of-block.yaml yaml 0 1 0 "ok=1 " <<'Y'
- note: |
    biome [X:2]
Y
reader_case wrapped.md script 3 0 1 "EMPTY SCAN" <<'M'
open temperate forest
biome [X:4].
M
reader_case wrapped-separator.md script 0 1 1 "ok=1 " <<'M'
the garden is wet
soil [X:1] | biome [X:2]
M
reader_case wrapped-item.md script 3 0 1 "EMPTY SCAN" <<'M'
- open temperate forest
  biome [X:4].
M
reader_case after-blank.md script 0 1 0 "ok=1 " <<'M'
the garden is wet

biome [X:2]
M
# A key may have spaces in it; a Markdown heading is a start.
reader_case spaced-key.yaml yaml 0 1 0 "ok=1 " <<'Y'
Broad scale: soil [X:1]
Y
reader_case heading.md script 0 1 0 "ok=1 " <<'M'
## kettle [X:8]
M
reader_case heading-closed.md script 1 1 0 "mismatch=1" "written='kettle'" <<'M'
### kettle [X:7] ###
M
reader_case heading-then-text.md script 0 2 0 "ok=2 " <<'M'
# soil [X:1]
biome [X:2]
M
# xref comments are not the name of a term; a byte order mark costs nothing.
reader_case xref.obo obo 0 1 1 "ok=1 " <<'O'
[Term]
id: X:5
name: mitochondrion
xref: X:5 ! encyclopedia page
O
mkdir -p "${WORK}/xref"
printf '[Term]\nid: X:1\nname: soil\nxref: Wikipedia:Soil ! encyclopedia page\n' > "${WORK}/xref/a.obo"
run_tool --no-network --offline-map "${MAP}" "${WORK}/xref"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1 " && hasnt "${WORK}/out" "unknown-prefix"; then
  ok "OBO xref: Wikipedia:Soil ! page is not paired"
else bad "OBO xref comment was paired (exit ${rc})" "${WORK}/out"; fi
# The ending rule. Text that is not the name but ENDS with it (`name [ID]`) or
# BEGINS with it (`ID ! name`), at a word boundary, may be a name inside a
# sentence or a name with a note: not read, said in the header, never OK.
unclear() { # fixture, reader, paired, header count, then the file on stdin
  local file="$1" reader="$2" pairs="$3" count="$4"
  reader_case "$file" "$reader" 3 "$pairs" 0 "EMPTY SCAN" "start of the name not certain" \
    "start unclear  : $count pair" "!MISMATCH" "!ok=1"
}
unclear 'a.yaml' yaml 1 1 <<'Y'
description: Samples of soil [X:1]
Y
unclear 'b.yaml' yaml 1 1 <<'Y'
description: The sample was taken from soil [X:1].
Y
unclear 'c.yaml' yaml 1 1 <<'Y'
description: Samples are listed, for example soil [X:1].
Y
unclear 'd.yaml' yaml 1 1 <<'Y'
value: 5 g soil [X:1]
Y
unclear 'e.yaml' yaml 1 1 <<'Y'
- Samples of soil [X:1]
Y
unclear 'a.md' script 1 1 <<'M'
Samples from the rhizosphere [X:3].
M
unclear 'b.md' script 1 1 <<'M'
For more on biomes, see the ENVO biome [X:2].
M
unclear 'c.md' script 1 1 <<'M'
Medium - soil [X:1]
M
unclear 'd.md' script 1 1 <<'M'
## About the soil [X:1]
M
unclear 'a.txt' txt 1 1 <<'T'
X:5 ! mitochondrion, the organelle
T
unclear 'b.txt' txt 1 1 <<'T'
X:6 ! cell (the unit)
T
unclear 'c.txt' txt 1 1 <<'T'
X:6 ! cell - see notes
T
unclear 'a.obo' obo 1 1 <<'O'
consider: X:7 ! garden, if cultivated
O
unclear 'b.obo' obo 1 1 <<'O'
is_a: X:2 ! biome ! checked 2024
O
unclear 'c.obo' obo 1 1 <<'O'
[Term]
id: X:6 ! cell (the unit)
O
unclear 'f.yaml' yaml 1 1 <<'Y'
- is_a: "X:6 ! cell (the unit)"
Y
# Not the ending rule: another word, a different name, or a pair a reader is sure of.
reader_case other-word.txt txt 1 1 0 "mismatch=1" "written='cellular wall'" "!start of the name not certain" <<'T'
X:6 ! cellular wall
T
reader_case other-name.txt txt 1 1 0 "mismatch=1" "written='kettle, the organelle'" "!start of the name not certain" <<'T'
X:5 ! kettle, the organelle
T
reader_case other-end.yaml yaml 1 1 0 "mismatch=1" "written='Samples of soil'" "!start of the name not certain" <<'Y'
description: Samples of soil [X:2]
Y
reader_case whole-value.yaml yaml 1 1 0 "mismatch=1" "written='garden'" "!start of the name not certain" <<'Y'
- value: "garden [X:1]"
Y
reader_case glued.md script 1 1 0 "mismatch=1" "written='Samples of the wetsoil'" "!start of the name not certain" <<'M'
Samples of the wetsoil [X:1]
M
reader_case before-name.txt txt 1 1 0 "mismatch=1" "written='the cell'" "!start of the name not certain" <<'T'
X:6 ! the cell
T
reader_case name-field.obo obo 1 1 0 "mismatch=1" "written='cell wall'" "!start of the name not certain" <<'O'
[Term]
id: X:6
name: cell wall
O
reader_case table.tsv tsv 1 1 0 "mismatch=1" "written='open soil'" "!start of the name not certain" <<'T'
id	label
X:1	open soil
T
# A wrong name that is the same string as a name the same file states as a name is
# judged as a name.
reader_case stated.obo obo 1 2 0 "mismatch=1" "written='cell wall'" "!start of the name not certain" <<'O'
[Term]
id: X:6
name: cell wall
is_a: X:6 ! cell wall
O
# Mixed: a good pair keeps its verdict, a bad one its, and the not-read one is only counted.
mkdir -p "${WORK}/unclear"
printf 'X:1 ! soil\nX:6 ! cell (the unit)\nX:2 ! kettle\nX:5 ! mitochondrion, the organelle\n' > "${WORK}/unclear/m.txt"
run_tool --no-network --offline-map "${MAP}" --json "${WORK}/unclear.json" "${WORK}/unclear"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "ok=1 " && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "pairs=2" \
   && has "${WORK}/out" "start unclear  : 2 pairs set aside -- start of the name not certain" \
   && has "${WORK}/out" "m.txt:2  X:6  written 'cell (the unit)', the term is 'cell'" \
   && python3 - "${WORK}/unclear.json" <<'PY'
import json, sys
j = json.load(open(sys.argv[1]))
rows = {(r["curie"], r["written"]) for r in j["rows"]}
listed = sorted((p["curie"], p["written"], p["ontology"]) for p in j["start_not_certain_pairs"])
sys.exit(not (j["counts"]["start_not_certain"] == 2 and j["counts"]["ok"] == 1 and j["counts"]["mismatch"] == 1
              and listed == [("X:5", "mitochondrion, the organelle", "mitochondrion"),
                             ("X:6", "cell (the unit)", "cell")]
              and ("X:5", "mitochondrion, the organelle") not in rows))
PY
then ok "start of the name not certain: counted in the header and listed in the JSON, never OK, a real mismatch still exit 1"
else bad "start of the name not certain: header, JSON or exit code" "${WORK}/out"; fi
printf 'X:1 ! soil\nX:6 ! cell (the unit)\n' > "${WORK}/unclear/m.txt"
run_tool --no-network --offline-map "${MAP}" "${WORK}/unclear"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "ok=1 " && has "${WORK}/out" "pairs=1" && has "${WORK}/out" "start of the name not certain"; then
  ok "start of the name not certain: not counted as a pair, and said, beside a clean one"
else bad "start of the name not certain beside a good pair" "${WORK}/out"; fi
# A pair another reader made is judged as written, even when the same text also
# stands after `ID !`: the ending rule is for the new shapes only.
reader_case twice.txt txt 1 2 0 "mismatch=1" "written='mitochondrion, the organelle'" "!start of the name not certain" <<'T'
X:5 ! mitochondrion, the organelle
ontologyClass("X:5", "mitochondrion, the organelle")
T
# Review of round 3: wrong names must not go quiet.
# A key may hold a `#` inside a word; the line after it is a start.
reader_case hash-key.yaml yaml 1 1 0 "mismatch=1" "written='dessert'" <<'Y'
C# note: x
broad: dessert [X:2]
Y
# After a whole-line comment, a setext underline or a rule a Markdown line begins.
reader_case after-comment.md script 1 1 0 "mismatch=1" "written='dessert'" <<'M'
<!-- note -->
dessert [X:2]
M
reader_case after-setext.md script 1 1 0 "mismatch=1" "written='dessert'" <<'M'
title
=====
dessert [X:2]
M
reader_case after-dashes.md script 1 1 0 "mismatch=1" "written='dessert'" <<'M'
title
-----
dessert [X:2]
M
reader_case after-rule.md script 1 1 0 "mismatch=1" "written='dessert'" <<'M'
text
***
dessert [X:2]
M
reader_case after-underscores.md script 1 1 0 "mismatch=1" "written='dessert'" <<'M'
text
___
dessert [X:2]
M
# A line that follows a finished `[ID]` begins again: a list read in full, in every
# kind of carried text. A hard-wrapped name is still one name.
reader_case list-literal.yaml yaml 1 2 0 "ok=1 " "mismatch=1" "written='dessert'" <<'Y'
- note: |
    soil [X:1]
    dessert [X:2]
Y
# `|` between two terms, at the end of a line: the separator MIxS uses.
reader_case list-bar.yaml yaml 1 2 0 "ok=1 " "mismatch=1" "written='dessert'" <<'Y'
- note: |
    soil [X:1]|
    dessert [X:2]
Y
reader_case list-folded.yaml yaml 1 2 0 "ok=1 " "mismatch=1" "written='dessert'" <<'Y'
- note: >
  soil [X:1];
  dessert [X:2].
Y
reader_case list-plain.yaml yaml 1 2 0 "ok=1 " "mismatch=1" "written='dessert'" <<'Y'
- note: soil [X:1]
    dessert [X:2]
Y
reader_case list-quoted.yaml yaml 1 1 1 "mismatch=1" "written='dessert'" <<'Y'
- note: "soil [X:1]
  dessert [X:2]
  "
Y
reader_case list-paragraph.md script 1 2 0 "ok=1 " "mismatch=1" "written='dessert'" <<'M'
soil [X:1]
dessert [X:2]
M
reader_case list-item.md script 1 2 0 "ok=1 " "mismatch=1" "written='dessert'" <<'M'
- soil [X:1]
  dessert [X:2]
M
reader_case wrapped-name.yaml yaml 3 0 1 "EMPTY SCAN" <<'Y'
- note: |
    open temperate
    forest biome [X:4].
Y
# A hyphen or underscore joined straight to the name is part of one word.
reader_case hyphen.md script 1 1 0 "mismatch=1" "written='non-soil'" "!start of the name not certain" <<'M'
non-soil [X:1]
M
reader_case hyphen-after.txt txt 1 1 0 "mismatch=1" "written='cell-wall'" "!start of the name not certain" <<'T'
X:6 ! cell-wall
T
reader_case underscore-after.txt txt 1 1 0 "mismatch=1" "written='cell_wall'" "!start of the name not certain" <<'T'
X:6 ! cell_wall
T
reader_case underscore-before.md script 1 1 0 "mismatch=1" "written='non_soil'" "!start of the name not certain" <<'M'
non_soil [X:1]
M
# A synonym counts as the name too.
printf 'X:9\tsoil\tground|earth\n' >> "$MAP"
unclear 'syn.md' script 1 1 <<'M'
All about the earth [X:9]
M
# A broken .tsv: a quote inside a cell is text, one line is one row, and a row
# that cannot be read is counted and does not end the reading.
reader_case quote-text.tsv tsv 1 2 0 "ok=1 " "mismatch=1" "written='soil'" "!tsv rows" <<'T'
id	label	note
X:1	soil	"ground" soil
X:2	soil	fine
T
reader_case quote-first.tsv tsv 1 2 0 "ok=1 " "mismatch=1" "written='soil'" <<'T'
note	id	label
"ground" soil	X:1	soil
"ground" soil	X:2	soil
T
reader_case quote-middle.tsv tsv 0 1 0 "ok=1 " <<'T'
note	id	label
ab"c	X:1	soil
T
reader_case quote-line-break.tsv tsv 1 2 0 "ok=1 " "mismatch=1" "written='soil'" <<'T'
note	id	label
"line one
line two"	X:1	soil
n	X:2	soil
T
reader_case quote-tab.tsv tsv 0 1 0 "ok=1 " <<'T'
note	id	label
"a	b"	X:1	soil
T
reader_case quote-open.tsv tsv 4 3 0 "unresolved=1" "ok=2 " "reason=row-not-read" "tsv rows       : 1 row NOT read" <<'T'
id	label
X:1	soil
X:2	"soil
X:3	rhizosphere
T
reader_case quote-open-wrong.tsv tsv 1 3 0 "mismatch=1" "unresolved=1" "tsv rows       : 1 row NOT read" "written='soil'" <<'T'
id	label
X:1	soil
X:2	"soil
X:3	soil
T
reader_case quote-open-bare.tsv tsv 0 1 0 "ok=1 " "tsv rows       : 1 row NOT read" "unresolved=0" <<'T'
id	label	note
X:1	soil	fine
"gap
T
reader_case quote-open-last.tsv tsv 4 2 0 "unresolved=1" "ok=1 " "reason=row-not-read" <<'T'
id	label
X:1	soil
X:2	"soil
T
printf 'id\tlabel\r\nX:1\t"soil" x\r\nX:2\tbiome\r\n' > "$WORK/quote-crlf-in"
reader_case quote-crlf.tsv tsv 1 2 0 "mismatch=1" "ok=1 " "written='\"soil\" x'" < "$WORK/quote-crlf-in"
reader_case quote-comment.tsv tsv 0 1 0 "ok=1 " "!tsv rows" <<'T'
# a "comment
id	label
# it"s	odd
X:1	soil
T
mkdir -p "${WORK}/tsvjson"
printf 'id\tlabel\nX:1\tsoil\nX:2\t"soil\n' > "${WORK}/tsvjson/a.tsv"
run_tool --no-network --offline-map "${MAP}" --json "${WORK}/tsvjson.json" "${WORK}/tsvjson"; rc=$?
if [ $rc -eq 4 ] && has "${WORK}/out" "CANNOT-DETERMINE" && python3 - "${WORK}/tsvjson.json" <<'PY'
import json, sys
j = json.load(open(sys.argv[1]))
sys.exit(not (j["tsv_rows_not_read"] == [{"file": "a.tsv", "line": 3}] and j["counts"]["unresolved"] == 1))
PY
then ok "broken .tsv: the row not read is in the JSON and the verdict is CANNOT-DETERMINE (exit 4), not OK"
else bad "broken .tsv: JSON list or verdict" "${WORK}/out"; fi
run_tool --no-network --tolerate-unresolved --offline-map "${MAP}" "${WORK}/tsvjson"; rc=$?
if [ $rc -eq 4 ]; then ok "broken .tsv: --tolerate-unresolved does not forgive a row that was not read"
else bad "broken .tsv under --tolerate-unresolved (exit ${rc})" "${WORK}/out"; fi
printf '\357\273\277id\tlabel\nX:1\tsoil\n' > "$WORK/bom-in.tsv"
reader_case bom.tsv tsv 0 1 0 "ok=1 " < "$WORK/bom-in.tsv"
printf '\357\273\277[Term]\nid: X:1\nname: soil\n' > "$WORK/bom-in.obo"
reader_case bom.obo obo 0 1 0 "ok=1 " < "$WORK/bom-in.obo"
printf '\357\273\277Broad scale: soil [X:1]\n' > "$WORK/bom-in.yaml"
reader_case bom.yaml yaml 0 1 0 "ok=1 " < "$WORK/bom-in.yaml"
MAP="$original_map"

# Independent release cases. Check the actual label as well as the exit, even
# when the other column or a comment would coincidentally have passed.
mkdir -p "$WORK/release"
if python3 - "$TOOL" "$WORK/release" > "$WORK/results" <<'RELEASE'
import json, os
from pathlib import Path
import subprocess
import sys

# Each tuple gives the source, the exact readings (including repeats), then
# how many occurrences must remain unchecked. A bare digit means the map label,
# (digit, text) a different written value, and '?n' an unreadable row for id n.
names = {"1": "moss", "2": "frost", "3": "blue veil", "4": "雲霞",
         "5": "dew [soft]", "6": "dew! glow", "7": "frost moss", "8": "reed"}
cases = {
    "inline-delimiter.md": ("\x60option; Q:1 ! moss\x60", [], 1),
    "fake-header.tsv": ("Q:1\tid\tlabel\ntray\tQ:2\tfrost", [], 2),
    "prose.obo": ("is_a: Q:1 ! this is an editorial comment", [], 1),
    "relation-only.obo": ("[Typedef]\nid: has_rim\nname: has rim\nrelationship: has_rim Q:1 ! has rim", [], 1),
    "relation-case.obo": ("[Typedef]\nid: has_rim\nname: has rim\nrelationship: has_rim Q:1 ! Has rim moss", ["1"], 0),
    "single-relation.obo": ("relationship: Q:1 ! moss", [], 1),
    "list-bang.md": ("- Q:1 ! moss", ["1"], 0),
    "unsafe-name.tsv": ('note\tname\tid\n"a\t""b"""\tmoss\tQ:1\n\t\tQ:2', [], 2),
    "quote-resync.tsv": ('id\tlabel\nQ:1\t"moss\nQ:2\t"frost"', ["?1","2"], 0),
    "escaped-modifier.obo": (r'is_a: Q:1 {a=x\{y\}, b=c\,d} ! moss', ["1"], 0),
    "empty-modifier.obo": ('is_a: Q:1 {a= } ! moss', ["?1"], 0),
    "two-broken-names.obo": ('[Term]\nid: Q:1\nname: moss {a="x"\nname: frost {b="y"', ["?1"], 0),
    "broken-qualifier.obo": ('is_a: Q:1 {note="open" ! moss', ["?1"], 0),
    "two-bangs.md": ("Q:1 ! moss [Q:2]", [], 2),
    "value.yaml": ("item: moss [Q:1]", ["1"], 0),
    "valid-bang.yaml": ("is_a: Q:1 ! moss", ["1"], 0),
    "name-only.tsv": ("id\tname\nQ:1\tmoss", [], 1),
    "qualified.yaml": ("item: Q:1 ! moss {note='q'}", ["1"], 0),
    "order.tsv": ("OBJECT_label\tSubject_ID\tobject_ID\tSUBJECT_label\nfrost\tQ:1\tQ:2\tmoss", ["1","2"], 0),
    "comments.tsv": ('# format: test\n# Q:2\t"\nid\tlabel\nQ:1\tmoss', ["1"], 1),
    "duplicate.tsv": ("id\tlabel\tLABEL\nQ:1\tmoss\tfrost", ["?1"], 0),
    "missing-role.tsv": ("subject_id\tobject_label\tobject_id\nQ:1\tfrost\tQ:2", ["2"], 1),
    "tab.tsv": ('note\tid\tlabel\n"a\tb"\tQ:1\tmoss', ["1"], 0),
    "newline.tsv": ('id\tlabel\nQ:3\t"blue\nveil"', [("3","blue\nveil")], 0),
    "short.tsv": ("id\tnote\tlabel\nQ:1\tmoss\nQ:2\tx\tfrost", ["?1","2"], 0),
    "long.tsv": ("id\tlabel\nQ:1\tmoss\tfrost", ["?1"], 0),
    "leading.tsv": ("note\tid\tlabel\n\tQ:1\tmoss", ["1"], 0),
    "crlf.tsv": ("id\tlabel\r\nQ:1\tmoss\r\n", ["1"], 0),
    "cr.tsv": ("id\tlabel\rQ:1\tmoss\r", ["1"], 0),
    "bom.tsv": ("\ufeffid\tlabel\nQ:1\tmoss", ["1"], 0),
    "packed.tsv": ("id\tlabel\nQ:1|Q:2\tmoss", ["?1","?2"], 0),
    "restart.tsv": ("id\tlabel\tnote\nQ:1\tmoss\tx\nid\tnote\tlabel\nQ:2\tfrost\tmoss",
                    ["1",("2","moss")], 0),
    "bare.tsv": ("Q:1\tmoss\nQ:2\tfrost", [], 2),
    "sample.tsv": ("id\tname\tsample_id\nQ:1\tmoss\ttray-1", [], 1),
    "file.tsv": ("name\tid\nbatch.txt\tQ:1", [], 1),
    "role.tsv": ("id\tname\trole\nQ:2\tshift leader\teditor", [], 1),
    "both.tsv": ("id\tlabel\tname\nQ:1\tfrost\tmoss", [("1","frost")], 0),
    "csv.tsv": ("id,label\nQ:1,moss", [], 1),
    "broken.tsv": ('id\tlabel\nQ:1\t"moss', ["?1"], 0),
    "replacement.tsv": ('id\tlabel\nQ:1\tQ:2', ["?1"], 1),
    "empty-label.tsv": ("id\tlabel\nQ:1\t", [], 1),
    "metadata.obo": ('[Term]\nid: Q:1\nname: moss\nsynonym: "Q:2" EXACT []\nxref: Q:3 ! moss\ndef: "d" [Q:4]', ["1"], 3),
    "qualifier.obo": ('is_a: Q:1 {source="x ! y"} ! moss {note="ok"}', ["1"], 0),
    "escaped.obo": ('[Term]\nid: Q:6\nname: dew\\! glow', ["6"], 0),
    "reverse.obo": ("[Term]\nname: moss\nid: Q:1\n[Term]\nid: Q:2\nname: frost", ["1","2"], 0),
    "retired.obo": ("[Term]\nid: Q:1\nname: moss\nis_obsolete: true\nreplaced_by: Q:2 ! frost", ["1","2"], 0),
    "import.obo": ("format-version: 1.4\nimport: Q:1 ! moss", [], 1),
    "remark.obo": ("remark: Q:1 ! verify before release", [], 1),
    "alias.obo": ("[Term]\nid: Q:1\nname: moss\nalt_id: Q:2 ! frost", ["1"], 1),
    "review.obo": ("is_a: Q:1 ! TODO: verify branch", [], 1),
    "continued.obo": ("[Term]\nid: Q:1\nname: moss\\\n frost\n[Term]\nid: Q:2\nname: frost", ["2"], 1),
    "two.md": ("moss [Q:1]; frost [Q:2]", ["1","2"], 0),
    "nested.md": ("dew [soft] [Q:5]", ["5"], 0),
    "citation.md": ("moss [PMID:1]", [], 1),
    "citation.yaml": ("note: moss [PMID:1]", [], 1),
    "link.md": ("[about](#more) moss [Q:1]", [], 1),
    "series.md": ("moss [Q:1], frost [Q:2] and reed [Q:8]", ["1"], 2),
    "wrapped.md": ("frost\nmoss [Q:7]", [], 1),
    "unit.md": ("moss [mg] [Q:1]", [], 1),
    "number.md": ("moss [12] [Q:1]", [], 1),
    "unicode.yaml": ("item: 雲霞 [Q:4]", ["4"], 0),
    "long.md": ("moss [Q:1]" + " " * 100000, ["1"], 0),
    "cell-braces.md": ("| Q:1 ! moss {note=x | Q:2 ! jar | other} |", [("2", "jar")], 1),
    "table.md": ("| moss [Q:1] | frost [Q:2] |", ["1","2"], 0),
    "fence.md": ("~~~text\nmoss [Q:1]\n~~~", [], 1),
    "code.md": ("    moss [Q:1]", [], 1),
    "nested-list.md": ("- plants\n    - moss [Q:1]\n\t- frost [Q:2]", ["1","2"], 0),
    "first-word.obo": ("is_a: GO:9 ! I band\nis_a: GO:8 ! I-cell disease\nis_a: GO:7 ! Note class",
                       ["GO:9","GO:8","GO:7"], 0),
    "lower-note.obo": ("is_a: Q:1 ! todo: verify branch", [], 1),
    "label-value.tsv": ("id\tlabel\tnote\nQ:1\tmoss\tx\n\tlabel\t\nQ:2\tmoss\ty", ["1",("2","moss")], 0),
    "second-table.tsv": ("id\tlabel\nQ:1\tmoss\nid\tcolour\nQ:2\tblue", ["1","?2"], 0),
    "id-value.tsv": ("note\tid\tlabel\nx\tQ:1\tmoss\nrow7\tid\nx\tQ:2\tmoss", ["1","?2"], 0),
    "filled-padding.tsv": ("id\tlabel\t\nQ:1\ttray\tmoss\nQ:2\tfrost\ttray", [("1","tray"),"2"], 0),
    "blank-shift.tsv": ("id\tlabel\t\nQ:1\t\ttray\nQ:2\tfrost", ["?1","2"], 0),
    "wide-header.tsv": ("id\tlabel\t\nQ:1\tmoss\nQ:2\tmoss\t", ["1",("2","moss")], 0),
    "wide-rows.tsv": ("id\tlabel\nQ:1\tmoss\t\nQ:2\tfrost\t\t", ["1","2"], 0),
    "typedef.obo": ("[Typedef]\nid: part_of\ninverse_of: Q:1 ! frost\nrange: Q:2 ! frost", [("1","frost"),"2"], 0),
    "braces.obo": ("[Term]\nid: GO:6\nname: {[(a)b]c}d\nis_a: GO:6 ! {[(a)b]c}d\nis_a: Q:1 ! {[(a)b]c}d {s=\"x\"}",
                   ["GO:6","GO:6",("1","{[(a)b]c}d")], 0),
    "iri-key.obo": ('is_a: Q:1 {http://example.org/IAO_1="x"} ! frost\nis_a: Q:2 ! frost {http://example.org/a#b="x"}',
                    [("1","frost"),"2"], 1),
    "lost-line.obo": ('is_a: Q:1 {a="x"} {b="y"} ! moss\nis_a: Q:2 ! frost', ["?1","2"], 0),
    "lost-name.obo": ('[Term]\nid: Q:1\nname: moss {a="x"\n[Term]\nid: Q:2\nname: frost', ["?1","2"], 0),
    "aside.yaml": ("item: Q:1 ! moss {see notes}", ["1"], 0),
    "keyed.md": ("Phenotype: Q:1 ! moss\n- Cold things - Q:2 ! frost\n\n> Q:3 ! blue veil", ["1","2","3"], 0),
    "keyed.txt": ("phenotype: Q:1 ! frost", [("1","frost")], 0),
    "important.txt": ("Q:1 !important do this\nQ:2 !! deprecated", [], 2),
    "tight-bang.obo": ("is_a: Q:1 !jar\n[Term]\nid: Q:2 !frost", [], 2),
    "id-case.yaml": ("'Id': Q:1 ! jar", [], 1),
    "deprecated.obo": ("is_a: Q:1 !! deprecated", [], 1),
    "inline-code.md": ("\x60Q:1 ! moss\x60", [], 1),
    "bang.txt": ("Q:1 ! moss, Q:2 ! frost", ["1","2"], 0),
    "prose.txt": ("do not deploy Q:1 ! check this first", [], 1),
    "path.txt": ("https://example.invalid/Q:1 ! moss", [], 1),
    "other.txt": ("Q:1 ! Q:2", [], 2),
    "modifier.txt": ('Q:1 ! moss {note="x;y"}', ["1"], 0),
    "continued.yaml": ("item: Q:1 ! moss\n  frost", [], 1),
    "conflict.md": ("moss [Q:1]\nfrost [Q:1]", ["1",("1","frost")], 0),
    "opposite.md": ("dry moss [Q:1]\nQ:1 ! dry moss", [("1","dry moss"), ("1","dry moss")], 0),
    "same.md": ("moss [Q:1]; Q:1 ! moss", ["1","1"], 0),
    "collision.yaml": ("id: Q:1 ! moss\nlabel: frost", [], 1),
    "known.yaml": ("id: HP:Test91\nlabel: moss", ["HP:Test91"], 0),
    "known.txt": ('ontologyClass("HP:Test91", "moss")', ["HP:Test91"], 0),
    "legacy.yaml": ("id: Q:1\nlabel: moss", ["1"], 0),
    "legacy.txt": ('ontologyClass("Q:1", "moss")', ["1"], 0),
    "legacy.md": ("[moss HP:Test91](#term)", ["HP:Test91"], 0),
    "legacy-wrong.yaml": ("id: Q:1\nlabel: frost", [("1","frost")], 0),
}
mapping = {"Q:" + n: v for n, v in names.items()}
mapping.update({"PMID:1": "moss", "HP:Test91": "moss", "GO:9": "I band", "GO:8": "I-cell disease",
                "GO:7": "Note class", "GO:6": "{[(a)b]c}d"})


def expected(readings):
    rows = set()
    for item in readings:
        if isinstance(item, tuple):
            n, value = item
            ident = "Q:" + n
            status = "OK" if " ".join(value.split()) == mapping[ident] else "MISMATCH"
        elif item.startswith("?"):
            ident, value, status = "Q:" + item[1:], "", "UNRESOLVED"
        else:
            ident = item if ":" in item else "Q:" + item
            value, status = mapping[ident], "OK"
        rows.add((ident, value, status))
    verdicts = {r[2] for r in rows}
    return (1 if "MISMATCH" in verdicts else 4 if "UNRESOLVED" in verdicts else 0 if rows else 3), sorted(rows)


tool, directory = sys.argv[1:3]
root = Path(directory)
terms = root / "terms.tsv"
terms.write_text("".join(f"{k}\t{v}\n" for k, v in mapping.items()), encoding="utf8")
report = root / "result.json"
for file, (source, readings, skipped) in cases.items():
    path = root / file
    path.write_text(source, encoding="utf8")
    code, rows = expected(readings)
    result = subprocess.run(["bash", tool, "--no-network", "--offline-map", str(terms),
                             "--json", str(report), str(path)], stdout=subprocess.PIPE, timeout=120)
    data = json.loads(report.read_text(encoding="utf8"))
    report.unlink()
    actual = sorted((r["curie"], "" if r["note"] in ("row-not-read", "value-not-read") else r["written"], r["verdict"])
                    for r in data.get("rows", []))
    ext = path.suffix[1:]
    counts = data[("script" if ext == "md" else ext) + "_ids"]
    want = dict(paired=len(readings), unchecked=skipped, occurrences=len(readings) + skipped)
    unread = any(r[2] == "UNRESOLVED" for r in rows)
    verdict = {0: "OK", 1: "MISMATCH", 3: "EMPTY-SCAN", 4: "CANNOT-DETERMINE"}[code]
    printed = verdict + (" (UNKNOWABLE)" if code == 3 else "")
    if (result.returncode != code or data.get("exit") != code or data["verdict"] != verdict
            or data["counts"].get("pairs") != len(rows) or data.get("rows") is None
            or f"VERDICT {printed} — exit {code}" not in result.stdout.decode()
            or (file == "opposite.md" and
                (data["rows"][0]["line"] != 2 or [r["line"] for r in data["start_not_certain_pairs"]] != [1]))
            or rows != actual or counts != want
            or bool(data["tsv_rows_not_read"]) != (unread and ext == "tsv")):
        print("FAIL", file, result.returncode, actual, counts)
    else:
        print("PASS", file)

# TSV name columns. The expected readings, abstentions and diagnostics below
# are fixed by the fixture, independent of the reader's voting implementation.
import time

terms.write_text("N:1\tmoss\tvelvet|mist\nN:2\tfrost\trime|mist\nN:3\tblue veil\tmist\nN:4\treed\n"
                 "N:5\tobsolete haze\tfog\tobsolete\nN:6\tfern\nN:7\tbud\tbud; pale\n"
                 "N:8\train\nN:9\tdew\nN:10\t__ERROR__\nN:11\t__NOTFOUND__\n",
                 encoding="utf8")
header = "id\tname\n"
three = "N:1\tmoss\nN:2\tfrost\nN:3\tblue veil\n"
right = [("N:1", "moss", "OK"), ("N:2", "frost", "OK"), ("N:3", "blue veil", "OK")]
wrong = ("N:4", "moss", "MISMATCH")


def nodes(case, source, rows, unchecked=0, skipped=(), unread=(), paired=None, checker=tool):
    path = root / (case + ".tsv")
    path.write_bytes(source.encode())
    start = time.monotonic()
    result = subprocess.run(["bash", checker, "--no-network", "--offline-map", str(terms),
                             "--json", str(report), str(path)], capture_output=True, text=True, timeout=30)
    elapsed = time.monotonic() - start
    data = json.loads(report.read_text(encoding="utf8"))
    report.unlink()
    actual = sorted((r["curie"], r["written"], r["verdict"]) for r in data.get("rows", []))
    verdicts = {v for _, _, v in rows}
    code = 1 if "MISMATCH" in verdicts else 4 if "UNRESOLVED" in verdicts else 0 if rows else 3
    if paired is None:
        paired = len(rows)
    counts = dict(occurrences=paired + unchecked, paired=paired, unchecked=unchecked)
    held = [dict(file=path.name, line=line, column=column, rows=n, fit=fit, resolved=resolved)
            for line, column, n, fit, resolved in skipped]
    broken = [dict(file=path.name, line=n) for n in unread]
    ok = (result.returncode == code and actual == sorted(rows) and data["tsv_ids"] == counts
          and data["tsv_rows_not_read"] == broken and data.get("tsv_name_columns_not_proven", []) == held)
    if skipped:
        tables = {t["line"]: t["rows"] for t in held}
        n, m = len(tables), sum(tables.values())
        summary = f"{n} table{'s' if n != 1 else ''}, {m} row{'s' if m != 1 else ''} NOT checked"
        ok &= summary in result.stdout and "shifted columns" in result.stdout
        for t in held:
            ok &= ("%(file)s:%(line)d  %(column)s column not proven: %(fit)d of %(resolved)d fit" % t
                   in result.stdout)
    else:
        ok &= "column not proven" not in result.stdout
    print("PASS" if ok else "FAIL", path.name, "exit", result.returncode, data["tsv_ids"],
          "" if ok else (actual[:10], data.get("tsv_name_columns_not_proven")))
    return elapsed, result.stderr.splitlines()


nodes("three-only", header + three, right)
nodes("literal-separator", header + three + "N:7\tbud; pale", right + [("N:7", "bud; pale", "SYNONYM")])
nodes("packed-names", header + three + "N:4\treed|rush\nN:6\tfern;bud",
      right + [("N:4", "N:4 reed|rush", "UNRESOLVED"), ("N:6", "N:6 fern;bud", "UNRESOLVED")],
      unread=[5, 6])
nodes("packed-columns", "id\tname\tobject_id\tobject_name\n" +
      "".join(row + "\t" + row + "\n" for row in three.splitlines()) +
      "N:1|N:2\tmoss\tN:3|N:4\treed", right +
      [(f"N:{i}", "N:1|N:2 moss N:3|N:4 reed", "UNRESOLVED") for i in range(1, 5)],
      unread=[5], paired=10)
nodes("bom-restart", header + three + '\ufeff"ID"\t"Name"\nN:4\tjar', right, 1,
      [(5, "name", 1, 0, 1)])
nodes("typed-case", "ID\tNAME\tNAMES:string[]\n" +
      "".join(row + "\tx|y\n" for row in (three + "N:4\tmoss").splitlines()), right + [wrong])
nodes("shared-wrong", header + three + "N:1\tjar\nN:2\tjar\nN:3\tjar\n",
      right + [(c, "jar", "MISMATCH") for c, _, _ in right])
nodes("shared-right", header + "N:1\tmist\nN:2\tmist\nN:3\tmist\nN:4\tjar\n",
      [], 4, [(1, "name", 4, 1, 2)])
nodes("shared-failure", header + three + "N:1\tjar\nN:2\tbox\nN:10\tbox\n",
      right + [("N:1", "jar", "MISMATCH"), ("N:2", "box", "MISMATCH"), ("N:10", "box", "UNRESOLVED")])
nodes("kg-nodes", "id\tcategory\tname\nN:1\tcloud\tmoss\nN:2\tcloud\tfrost\n"
      "N:3\tcloud\tblue veil\nN:4\treed\tmoss\n", right + [wrong])
nodes("case-fold", header + "N:1\tMOSS\nN:2\tFroST\nN:3\tBlue-Veil\n",
      [("N:1", "MOSS", "OK"), ("N:2", "FroST", "OK"), ("N:3", "Blue-Veil", "OK")])
nodes("half-synonyms", header + "N:1\tvelvet\nN:2\trime\nN:3\tblue veil\nN:4\tmoss\n",
      [("N:1", "velvet", "SYNONYM"), ("N:2", "rime", "SYNONYM"), right[2], wrong])
nodes("retired", header + "N:5\thaze\nN:5\tfog\nN:5\treed\n" + "N:1\tmoss\nN:2\tfrost\n",
      right[:2] + [("N:5", "haze", "OBSOLETE"), ("N:5", "fog", "OBSOLETE"),
                   ("N:5", "reed", "MISMATCH")])
nodes("repeat-fifty", header + "N:1\tmoss\n" * 50 + "N:2\tfrost\nN:3\ttray\n",
      [], 52, [(1, "name", 52, 2, 3)])
nodes("repeat-wrong", header + "N:1\tfrost\n" * 50 + three, right + [("N:1", "frost", "MISMATCH")],
      paired=53)
nodes("tie", header + three + "N:4\tbatch\nN:6\ttray\nN:7\tjar\n", [], 6, [(1, "name", 6, 3, 6)])
nodes("roles-files-samples", "\ufeff# nodes\n# batch\nid\tcategory\tname\tdescription\n"
      "N:1\ta\tmoss\tmist\nN:2\tb\tfrost\train\n" +
      "".join(f"N:{i}\ttray\t{v}\tbox\n" for i, v in enumerate(
          ["lead", "file.tsv", "jar", "batch", "tray", "sample", "helper"], 3)),
      [], 9, [(3, "name", 9, 2, 9)])
nodes("one-accident", header + "N:1\tmoss\nN:2\tclerk\nN:3\ta.tsv\n", [], 3, [(1, "name", 3, 1, 3)])
nodes("shift-one", header + "N:1\tfrost\nN:2\tblue veil\nN:3\treed\nN:4\tmoss\n",
      [], 4, [(1, "name", 4, 0, 4)])
nodes("sorted-neighbours", header + "N:2\tblue veil\nN:3\tfrost\nN:4\tmoss\nN:1\treed\n",
      [], 4, [(1, "name", 4, 0, 4)])
nodes("two-skipped", header + "N:1\tmoss\nN:2\tfrost\n" + header + "N:3\tblue veil\nN:4\treed\n",
      [], 4, [(1, "name", 2, 2, 2), (4, "name", 2, 2, 2)])
nodes("two-tables", header + three + "N:4\tmoss\n# restart\nname\tid\nmoss\tN:1\nbox\tN:2\n",
      right + [wrong], 2, [(7, "name", 2, 1, 2)])
nodes("name-then-label", header + "N:1\tmoss\nlabel\tid\nmoss\tN:4\n",
      [wrong], 1, [(1, "name", 1, 1, 1)])
nodes("two-columns", "subject_id\tobject_name\tobject_id\tsubject_name\n"
      "N:1\tmoss\tN:1\tmoss\nN:2\tjar\tN:2\tfrost\nN:3\tbox\tN:3\tblue veil\nN:4\ta.tsv\tN:4\tmoss\n",
      right + [wrong], 4, [(1, "object_name", 4, 1, 4)])
nodes("unknown-stable", header + three + "FAKE:1\tmist\nN:11\tfoam\n",
      right + [("FAKE:1", "mist", "UNRESOLVED"), ("N:11", "foam", "UNRESOLVED")])
nodes("unknown-rejected", header + "N:1\tmoss\nFAKE:1\tmist\n" * 3, [], 6, [(1, "name", 6, 1, 1)])
unanswered = [(c, v, "UNRESOLVED") for c, v, _ in right]
nodes("missing-can-pass", header + "N:1\tmoss\nN:2\tfrost\nN:10\tbox\n",
      unanswered[:2] + [("N:10", "box", "UNRESOLVED")])
nodes("missing-can-fail", header + three + "N:4\tmoss\nN:6\tjar\nN:10\tmist\n",
      unanswered + [("N:4", "moss", "UNRESOLVED"), ("N:6", "jar", "UNRESOLVED"),
                    ("N:10", "mist", "UNRESOLVED")])
nodes("all-missing", header + "N:10\tbox\nFAKE:1\tmist\n" + "N:1\tmoss\nN:2\tfrost\n",
      [("N:10", "box", "UNRESOLVED"), ("FAKE:1", "mist", "UNRESOLVED")] + unanswered[:2])
# Names of our own things and terms that do not exist can never be answered: no doubt, no alarm.
nodes("private-ids", header + "SAMPLE:1\tblood\nSAMPLE:2\tliver\nN:11\tskin\nFAKE:1\tmist\n",
      [], 4, [(1, "name", 4, 0, 0)])
# From real node tables: empty cells at the end left off, typed column names.
nodes("short-rows", "id\tname\tcategory\ttaxon\n" + three + "N:4\tmoss\tcloud\nN:6\tfern\ta\tb\nN:7\n",
      right + [wrong, ("N:6", "fern", "OK"), ("N:7", "N:7", "UNRESOLVED")], unread=[7])
# A cell lost between the identifier and its name: the synonym slides into the name.
nodes("lost-between", "id\tcategory\tlabel\tsynonym\nN:1\ta\tmoss\tvelvet\nN:2\twrong words\trime\n",
      right[:1] + [("N:2", "N:2 wrong words rime", "UNRESOLVED")], unread=[3])
nodes("lost-between-name", "id\tcategory\tname\tsynonym\n" + "".join(
      f"N:{i}\ta\t{v}\tz\n" for i, v in ((1, "moss"), (2, "frost"), (3, "blue veil"))) + "N:1\twrong words\tvelvet\n",
      right + [("N:1", "N:1 wrong words velvet", "UNRESOLVED")], unread=[5])
nodes("many-samples", header + three + "".join(f"N:{i}\tdonor {k}\n" for i in (1, 2, 3) for k in range(5)),
      [], 18, [(1, "name", 18, 3, 8)])  # three names plus five shared sample spellings
nodes("samples-unanswered", header + three + "N:1\tdonor 1\nN:2\tdonor 2\nN:10\tbox\n",
      unanswered + [("N:1", "donor 1", "UNRESOLVED"), ("N:2", "donor 2", "UNRESOLVED"), ("N:10", "box", "UNRESOLVED")])
nodes("typed-header", "id\tname\tall_names:string[]\t:LABEL\n" +
      "".join(l + "\ta\tb\n" for l in (three + "N:4\tmoss").split("\n")), right + [wrong])
nodes("lost-first-cell", "note\tid\tlabel\textra\nx\tN:1\tmoss\ty\nN:2\tmoss\ty\n",
      right[:1] + [("N:2", "N:2 moss y", "UNRESOLVED")], unread=[3])
nodes("label-first", "id\tlabel\tname\nN:1\tjar\tmoss\nN:2\t\tfrost\nN:3\tblue veil\tblue veil\n",
      [("N:1", "jar", "MISMATCH"), right[2]], 1)
nodes("subject-label-first", "subject_id\tsubject_label\tid\tname\n"
      "N:1\tfrost\tN:1\tmoss\nN:2\tfrost\tN:2\tfrost\nN:3\tblue veil\tN:3\tblue veil\n",
      [("N:1", "frost", "MISMATCH")] + right[1:], 3)
nodes("ignore-other-fields", "id\tcategory\tdescription\nN:1\tmoss\tmoss\nN:2\tfrost\tfrost\n"
      "N:3\tblue veil\tblue veil\n", [], 3)
nodes("quoted-nodes", '\ufeff# note\n"ID"\tcategory\t"Name"\t\n"N:1"\t"a\tb"\t"moss"\n'
      'N:2\t"cloud ""x"""\tfrost\t\t\nN:3\train\t"blue\nveil"\nN:4\treed\tmoss\n'
      'N:6\tshort\nN:7\tbud\tbud\textra\tover\nN:8\tmist\t\n',
      right[:2] + [("N:3", "blue\nveil", "OK"), wrong, ("N:6", "N:6 short", "UNRESOLVED"),
                   ("N:7", "N:7 bud bud extra over", "UNRESOLVED")], 1, unread=[8, 9])

# Multiple scan roots may contain the same relative path.
def several(case, files, code, okay, **options):
    directory = root / case
    directory.mkdir()
    for name, text in files.items():
        path = directory / name
        path.parent.mkdir(exist_ok=True)
        if text is None:
            path.symlink_to(directory.resolve() / "absent")
        else:
            path.write_text(text, encoding="utf8")
    roots = sorted(directory.iterdir())
    for name in options.get("closed", ()):
        (directory / name).chmod(0)
    result = subprocess.run(["bash", tool, "--no-network", "--offline-map", str(terms), *options.get("flags", ()),
                             "--json", str(report), *map(str, roots)], capture_output=True, text=True, timeout=30)
    for name in options.get("closed", ()):
        (directory / name).chmod(0o700)
    data = json.loads(report.read_text(encoding="utf8"))
    report.unlink()
    passed = (result.returncode == data.get("exit") == code and data["counts"]["ok"] == okay
              and f"VERDICT {data['verdict']} — exit {code}" in result.stdout
              and len({r["file"] for r in data["rows"]}) == options.get("sites", 1)
              and len(data.get("files_not_read", [])) == options.get("unread", 0))
    print("PASS" if passed else "FAIL", case, result.returncode, data["counts"])


several("same-path", {"one/n.tsv": header + three, "two/n.tsv": header + three}, 0, 6, sites=2)

several("mixed-read", {"one/ok.tsv": header + three, "two/held.tsv": header + "N:1\tmoss",
                       "three/missing.tsv": None}, 4, 3, unread=1)
if os.geteuid():    # root opens every folder
    several("closed-folder", {"one/ok.tsv": header + three, "two/held.tsv": header + "N:1\ttray"},
            4, 3, unread=1, closed=["two"], flags=["--tolerate-unresolved"])
# A separator in the name of a term nobody knows is still only a failed lookup.
several("unknown-separator", {"one/ok.tsv": "id\tlabel\nN:1\tmoss\nN:404\treed; rush\n"},
        0, 1, flags=["--tolerate-unresolved"])

# Count actual cache misses, including offline calls. No timing hooks in the shipped CLI.
probe = root / "lookup-count.sh"
marker = "def _resolve_uncached(curie):"
probe.write_text(Path(tool).read_text(encoding="utf8").replace(
    marker, marker + '\n    print(curie, file=sys.stderr)'), encoding="utf8")
large = (three + "N:4\treed\n") * 24999 + three + "N:4\tmoss\n"
expected_large = right + [("N:4", "reed", "OK"), wrong]
baseline, calls = nodes("large-label", "id\tlabel\n" + large, expected_large, paired=100000, checker=probe)
elapsed, other = nodes("large-name", header + large, expected_large, paired=100000, checker=probe)
ok = sorted(calls) == sorted(other) == ["N:1", "N:2", "N:3", "N:4"] and elapsed <= 1.5 * baseline + 0.25
print("PASS" if ok else "FAIL", "100000 rows, label/name seconds %.3f/%.3f lookups %d/%d" %
      (baseline, elapsed, len(calls), len(other)))
RELEASE
then
  while read -r result detail; do
    if [ "$result" = PASS ]; then ok "release $detail"
    else bad "release $detail"; fi
  done < "$WORK/results"
else bad "release cases did not finish" "$WORK/results"; fi

# ── a file the checker did not read is never clean ─────────────────────
# BEGIN-218
echo ""
echo "── FILES NOT READ, NAMED, AND NEVER CLEAN (offline map) ─────────────────"
MAP218="${WORK}/map218.tsv"
cat > "${MAP218}" <<'M'
HP:0001250	Seizure	Seizures|Epileptic seizure
NCIT:C51899	Radical Cystoprostatectomy	Cystoprostatectomy
NCIT:C5189	Breast Extraskeletal Osteosarcoma	Breast Osteosarcoma
MONDO:0007947	Marfan syndrome	MFS
M

# n218 <exit> <dir> <name> <needle>...   a needle starting with ! must be ABSENT;
# json:<needle> and json:!<needle> are looked for in the --json report instead.
# Extra tool arguments go in N218_FLAGS.
n218() {
  local want="$1" dir="$2" name="$3" miss="" n; shift 3
  rm -f "${WORK}/n218.json"
  run_tool --offline-map "${MAP218}" ${N218_FLAGS:-} --json "${WORK}/n218.json" "${WORK}/${dir}"; local rc=$?
  [ $rc -eq "$want" ] || miss="exit ${rc}, wanted ${want}"
  for n in "$@"; do
    case "$n" in
      'json:!'*) hasnt "${WORK}/n218.json" "${n#json:!}" || miss="${miss}; json has '${n#json:!}'" ;;
      'json:'*)  has   "${WORK}/n218.json" "${n#json:}"  || miss="${miss}; json lacks '${n#json:}'" ;;
      '!'*)      hasnt "${WORK}/out" "${n#!}" || miss="${miss}; has '${n#!}'" ;;
      *)         has   "${WORK}/out" "$n"     || miss="${miss}; lacks '$n'" ;;
    esac
  done
  if [ -z "$miss" ]; then ok "$name"; else bad "$name (${miss})" "${WORK}/out"; fi
}

# 1 — encodings. Bytes are written by Python so that no tool's idea of a
# line ending or a byte order mark gets in the way.
mkdir -p "${WORK}/e1_u16le" "${WORK}/e1_u16be" "${WORK}/e1_u32le" "${WORK}/e1_u32be" "${WORK}/e1_nul" \
         "${WORK}/e1_bad16" "${WORK}/e1_bad32" "${WORK}/e1_nulutf8" "${WORK}/e1_latin1" "${WORK}/e1_latin1_noid" \
         "${WORK}/e1_u8bom"
python3 - "${WORK}" <<'PY'
import codecs, sys
w = sys.argv[1]
bad = 'id: "NCIT:C5189"\nlabel: "Radical Cystoprostatectomy"\n'
good = 'id: "HP:0001250"\nlabel: "Seizure"\n'
def put(name, data):
    with open(w + "/" + name, "wb") as fh:
        fh.write(data)
put("e1_u16le/t.yaml", codecs.BOM_UTF16_LE + bad.encode("utf-16-le"))
put("e1_u16be/t.yaml", codecs.BOM_UTF16_BE + bad.encode("utf-16-be"))
put("e1_u32le/t.yaml", codecs.BOM_UTF32_LE + bad.encode("utf-32-le"))
put("e1_u32be/t.yaml", codecs.BOM_UTF32_BE + bad.encode("utf-32-be"))
put("e1_u8bom/t.yaml", codecs.BOM_UTF8 + bad.encode())
# UTF-16 with no mark: every other byte is NUL.
put("e1_nul/ok.yaml", good.encode())
put("e1_nul/t.yaml", bad.encode("utf-16-le"))
# A mark that promises UTF-16 or UTF-32 and then does not deliver.
put("e1_bad16/ok.yaml", good.encode())
put("e1_bad16/t.yaml", codecs.BOM_UTF16_LE + bad.encode("utf-16-le") + b"x")
put("e1_bad32/ok.yaml", good.encode())
put("e1_bad32/t.yaml", codecs.BOM_UTF32_LE + b"\x00\x00\x11\x00")
# A UTF-8 file with one NUL byte in it.
put("e1_nulutf8/t.yaml", bad.encode() + b"\x00")
# Latin-1: not valid UTF-8, an identifier in it, and a control that has none.
put("e1_latin1/t.yaml", ("# caf\xe9\n" + good).encode("latin-1"))
put("e1_latin1/ok.yaml", ("# caf\u00e9\n" + good).encode())
put("e1_latin1_noid/t.txt", "caf\xe9 au lait\n".encode("latin-1"))
put("e1_latin1_noid/ok.yaml", good.encode())
PY
for e in u16le u16be u32le u32be u8bom; do
  n218 1 "e1_${e}" "encodings: a UTF-16/32 or UTF-8 file with a byte order mark is decoded and read (${e}) -> MISMATCH" \
    "mismatch=1" "files read     : 1" "written='Radical Cystoprostatectomy'" "!files NOT read"
done
n218 4 e1_nul "encodings: a file with a NUL byte and no mark is NOT read -> exit 4, never OK" \
  "files NOT read : 1" "t.yaml" "VERDICT CANNOT-DETERMINE" "!VERDICT OK" "json:\"files_not_read\": [" "json:\"t.yaml\""
n218 4 e1_nulutf8 "encodings: a UTF-8 file with one NUL byte is NOT read -> exit 4, not EMPTY SCAN" \
  "files NOT read : 1" "VERDICT CANNOT-DETERMINE" "!EMPTY SCAN"
n218 4 e1_bad16 "encodings: a UTF-16 mark on bytes that do not decode is NOT read -> exit 4" \
  "files NOT read : 1" "t.yaml" "!VERDICT OK"
n218 4 e1_bad32 "encodings: a UTF-32 mark on bytes that do not decode is NOT read -> exit 4" \
  "files NOT read : 1" "t.yaml" "!VERDICT OK"
N218_FLAGS="--tolerate-unresolved" n218 4 e1_nul "encodings: --tolerate-unresolved does not forgive a file that was not read" \
  "files NOT read : 1" "!OK-WITH-UNRESOLVED"
n218 0 e1_latin1 "encodings: a Latin-1 file with an identifier in it is read as before (exit 0) and named once" \
  "files not UTF-8: 1" "t.yaml" "files read     : 2" "VERDICT OK" "json:\"files_not_utf8\": [" "json:\"t.yaml\""
n218 0 e1_latin1_noid "encodings: a Latin-1 file with no identifier in it is read as before and not named" \
  "files read     : 2" "!files not UTF-8" "json:\"files_not_utf8\": []"

# 2 — linked folders are not followed (a loop would never end), but they are named
# like `build`, with the number of files of a type we read, counted without following
# further links. A link to a folder inside the same scan root is named too.
mkdir -p "${WORK}/l2/real" "${WORK}/l2/other" "${WORK}/l2out/outside" "${WORK}/l2bad/real"
printf '%s\n' 'id: "HP:0001250"' 'label: "Seizure"' > "${WORK}/l2/real/a.yaml"
printf '%s\n' 'id: "MONDO:0007947"' 'label: "Marfan syndrome"' > "${WORK}/l2out/outside/b.yaml"
printf '%s\n' 'id: "HP:0001250"' 'label: "Seizure"' > "${WORK}/l2out/outside/c.txt"
ln -s ../l2out/outside "${WORK}/l2/ext"        # a link out of the scan root
ln -s real "${WORK}/l2/inroot"                 # a link to a folder inside the same root
ln -s .. "${WORK}/l2/real/up"                  # a loop
ln -s other "${WORK}/l2/emptylink"             # a link to a folder with nothing we read: nothing to say
printf '%s\n' 'id: "NCIT:C5189"' 'label: "Radical Cystoprostatectomy"' > "${WORK}/l2bad/real/a.yaml"
ln -s real "${WORK}/l2bad/inroot"
n218 0 l2 "links: linked folders are named with their file counts, in the header and the JSON; the loop ends; exit 0 as before" \
  "linked dirs    : 3 directories NOT followed, holding files of a type this tool reads: ext (2), inroot (1), real/up (1)" \
  "files read     : 1" "VERDICT OK" "!emptylink" 'json:"linked_dirs": [' 'json:"dir": "ext"' 'json:"files": 2'
n218 1 l2bad "links: a mismatch still exits 1 beside a linked folder (the exit code does not change)" \
  "linked dirs    : 1 directory NOT followed" "inroot (1)" "mismatch=1"
n218 0 l2/real "links: a scan root that is itself inside a loop still ends, and names only the link" \
  "linked dirs    : 1 directory NOT followed" "up (1)"

# 3 — file endings in any letter case, for every type: .PY, .Json, .TSV read as .py, .json, .tsv.
c3_sample() { # <ext>: one wrong pair, written the way that type is read
  case "$1" in
    java|kt|py|ts|tsx|js|jsx|mjs|cjs|mts|cts) printf '%s\n' 'const x = ontologyClass("NCIT:C5189", "Radical Cystoprostatectomy")' ;;
    json) printf '%s\n' '{"id": "NCIT:C5189", "label": "Radical Cystoprostatectomy"}' ;;
    yaml|yml|rst|proto) printf '%s\n' 'id: "NCIT:C5189"' 'label: "Radical Cystoprostatectomy"' ;;
    md|mdx|markdown) printf '%s\n' 'Radical Cystoprostatectomy [NCIT:C5189]' ;;
    txt) printf '%s\n' 'NCIT:C5189 ! Radical Cystoprostatectomy' ;;
    obo) printf '%s\n' '[Term]' 'id: NCIT:C5189' 'name: Radical Cystoprostatectomy' ;;
    tsv) printf 'id\tlabel\nNCIT:C5189\tRadical Cystoprostatectomy\n' ;;
    rs) printf '%s\n' 'fn f() { let d = HpoTermData::from_str("NCIT:C5189", "Radical Cystoprostatectomy", "x"); }' ;;
  esac
}
for ext in obo tsv java rst yaml yml json md txt py proto kt ts js rs tsx jsx mjs cjs mts cts mdx markdown; do
  up="$(printf '%s' "$ext" | tr 'a-z' 'A-Z')"
  mix="$(printf '%s' "${ext:0:1}" | tr 'a-z' 'A-Z')${ext:1}"
  miss=""
  k=0
  for v in "$ext" "$up" "$mix"; do
    k=$((k+1))     # one folder each: a file system that ignores case would merge .py and .PY
    mkdir -p "${WORK}/c3_${ext}_${k}"
    c3_sample "$ext" > "${WORK}/c3_${ext}_${k}/a.${v}"
    run_tool --offline-map "${MAP218}" "${WORK}/c3_${ext}_${k}"; rc=$?
    if [ "$v" = "$ext" ]; then ref="$(grep -F 'SUMMARY' "${WORK}/out")"; [ $rc -eq 1 ] || miss="$miss; .$v exit $rc, wanted 1"; fi
    [ $rc -eq 1 ] && [ "$(grep -F 'SUMMARY' "${WORK}/out")" = "$ref" ] || miss="$miss; .$v does not read like .$ext"
  done
  if [ -z "$miss" ]; then ok "case: .${up} and .${mix} are read exactly like .${ext} (MISMATCH, same summary)"
  else bad "case: .${up} / .${mix} not read like .${ext} (${miss#; })" "${WORK}/out"; fi
done
mkdir -p "${WORK}/c3_build/build"
printf '%s\n' '{"id": "HP:0001250", "label": "Seizure"}' > "${WORK}/c3_build/build/a.JSON"
printf '%s\n' 'id: "HP:0001250"' 'label: "Seizure"' > "${WORK}/c3_build/ok.yaml"
n218 0 c3_build "case: an upper-case .JSON in a skipped folder is counted like a .json" "build (1)"
# A file named on the command line is read whatever its ending. An ending we do not know
# means the line patterns only (ontologyClass calls, id: and label: lines): no language reader,
# no `ID ! name`. The same file is not read at all when it is found in a folder.
mkdir -p "${WORK}/c3_named"
printf '%s\n' 'x = ontologyClass("NCIT:C5189", "Radical Cystoprostatectomy")' > "${WORK}/c3_named/a.xyz"
printf '%s\n' 'NCIT:C5189 ! Radical Cystoprostatectomy' > "${WORK}/c3_named/b.xyz"
run_tool --offline-map "${MAP218}" "${WORK}/c3_named/a.xyz"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1"; then ok "named directly: an unknown ending is read with the line patterns (ontologyClass call -> MISMATCH)"
else bad "named directly: an unknown ending should be read with the line patterns (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP218}" "${WORK}/c3_named/b.xyz"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "EMPTY SCAN"; then ok "named directly: an unknown ending gets no \`ID ! name\` reader (EMPTY SCAN, exit 3)"
else bad "named directly: \`ID ! name\` in an unknown ending should not be read (got exit ${rc})" "${WORK}/out"; fi
run_tool --offline-map "${MAP218}" "${WORK}/c3_named"; rc=$?
if [ $rc -eq 3 ] && has "${WORK}/out" "EMPTY SCAN"; then ok "in a folder: an unknown ending is not read at all (EMPTY SCAN, exit 3)"
else bad "in a folder: an unknown ending should not be read (got exit ${rc})" "${WORK}/out"; fi

# 4 — JSON that does not parse and holds an identifier-shaped token: the line patterns
# still run and their pairs still count, and the file is also a file NOT read, so the
# verdict is exit 4 (or 1 with a mismatch), never OK.
mkdir -p "${WORK}/j4_ok" "${WORK}/j4_bad" "${WORK}/j4_noid" "${WORK}/j4_deep" "${WORK}/j4_py"
printf '%s\n' '{' '  "id": "HP:0001250",' '  "label": "Seizure"' > "${WORK}/j4_ok/cut.json"
printf '%s\n' '{' '  "id": "NCIT:C5189",' '  "label": "Radical Cystoprostatectomy"' > "${WORK}/j4_bad/cut.json"
printf '%s\n' '{"a": 1,' > "${WORK}/j4_noid/cut.json"
printf '%s\n' 'id: "HP:0001250"' 'label: "Seizure"' > "${WORK}/j4_noid/ok.yaml"
python3 -c 'print("[" * 3000 + "\"HP:0001250\"" + "]" * 3000)' > "${WORK}/j4_deep/deep.json"
printf '%s\n' 'id: "HP:0001250"' 'label: "Seizure"' > "${WORK}/j4_deep/ok.yaml"
printf '%s\n' 'def (:' 'id: "HP:0001250"' 'label: "Seizure"' > "${WORK}/j4_py/broken.py"
n218 4 j4_ok "JSON that does not parse: its pair still counts (ok=1) and the file is NOT read -> exit 4, never OK" \
  "ok=1 " "files NOT read : 1" "cut.json  (JSON does not parse" "cannot parse JSON" "VERDICT CANNOT-DETERMINE" "!VERDICT OK" \
  'json:"files_not_read": [' 'json:"files_not_read_reasons"'
N218_FLAGS="--tolerate-unresolved" n218 4 j4_ok "JSON that does not parse: --tolerate-unresolved does not forgive it" "files NOT read : 1" "!OK-WITH-UNRESOLVED"
n218 1 j4_bad "JSON that does not parse: a mismatch the line patterns find is still exit 1, and the file is named" \
  "mismatch=1" "files NOT read : 1" "cut.json"
n218 0 j4_noid "JSON that does not parse and holds no identifier-shaped token: not named, as before" \
  "!files NOT read" "cannot parse JSON" "VERDICT OK"
n218 4 j4_deep "JSON nested too deep for the reader: the same, exit 4" "files NOT read : 1" "deep.json" "nesting too deep"
n218 0 j4_py "another reader's warning stays a warning: a Python file that does not parse is not a file NOT read" \
  "cannot parse Python" "!files NOT read" "VERDICT OK"

# 5 — comparing labels: the letters and digits of every script count (NFKC, case folded);
# space, punctuation and case are still ignored. Before, every character outside a-z and
# 0-9 was dropped, so two labels in Cyrillic, Greek or Chinese were always "the same".
cat >> "${MAP218}" <<'M'
HP:0002001	Zürich fever
HP:0002002	Лихорадка
HP:0002003	Straße
HP:0002005	—
HP:0002006	Source é
HP:0002007	Ἐπιληψία
M
mkdir -p "${WORK}/n5_cyr" "${WORK}/n5_cyr_ok" "${WORK}/n5_uml" "${WORK}/n5_uml_ok" "${WORK}/n5_full" "${WORK}/n5_fold" \
         "${WORK}/n5_punct" "${WORK}/n5_dash" "${WORK}/n5_again" "${WORK}/n5_field" "${WORK}/n5_greek"
printf '%s\n' 'id: "HP:0002002"' 'label: "Простуда"' > "${WORK}/n5_cyr/a.yaml"
printf '%s\n' 'id: "HP:0002002"' 'label: "лихорадка"' > "${WORK}/n5_cyr_ok/a.yaml"
printf '%s\n' 'id: "HP:0002001"' 'label: "Zörich fever"' > "${WORK}/n5_uml/a.yaml"
printf '%s\n' 'id: "HP:0002001"' 'label: "ZÜRICH  fever!"' > "${WORK}/n5_uml_ok/a.yaml"
printf '%s\n' 'id: "HP:0001250"' 'label: "ＳＥＩＺＵＲＥ"' > "${WORK}/n5_full/a.yaml"
printf '%s\n' 'id: "HP:0002003"' 'label: "STRASSE"' > "${WORK}/n5_fold/a.yaml"
printf '%s\n' 'id: "HP:0001250"' 'label: "seizure."' 'id: "MONDO:0007947"' 'label: "Marfan - syndrome"' > "${WORK}/n5_punct/a.yaml"
printf '%s\n' 'id: "HP:0002005"' 'label: "名前"' > "${WORK}/n5_dash/a.yaml"
printf '%s\n' 'id: "HP:0002007"' 'label: "Ἐπιληψία"' 'id: "HP:0001250"' 'label: "Seizure"' > "${WORK}/n5_greek/a.yaml"
# where norm decides more than "same label": the text is the identifier written again
printf '%s\n' 'v = [("HP:0001250", "Ä0001250"), ("MONDO:0007947", "Marfan syndrome")]' > "${WORK}/n5_again/a.py"
# ... and whether a field word is the real name of some term of the ontology
printf '%s\n' 'v = [("HP:0001250", "source"), ("MONDO:0007947", "Marfan syndrome")]' > "${WORK}/n5_field/a.py"
n218 1 n5_cyr "labels: two different Cyrillic labels are a MISMATCH (they used to be 'the same')" "mismatch=1" "written='Простуда'"
n218 0 n5_cyr_ok "labels: a Cyrillic label in another case is OK" "ok=1 " "mismatch=0"
n218 1 n5_uml "labels: ö is not ü (the letter used to be dropped, so these were 'the same')" "mismatch=1"
n218 0 n5_uml_ok "labels: case, space and punctuation are still ignored beside non-ASCII letters" "ok=1 " "mismatch=0"
n218 0 n5_full "labels: NFKC, full-width letters read as plain ones" "ok=1 " "mismatch=0"
n218 0 n5_fold "labels: case folding, STRASSE is Straße" "ok=1 " "mismatch=0"
n218 0 n5_punct "labels: plain a-z labels, space, case and punctuation ignored as before" "ok=2 " "mismatch=0"
n218 1 n5_dash "labels: a label with no letter or digit is compared stripped, not as the empty string" "mismatch=1"
n218 0 n5_greek "labels: a Greek label equal to itself is OK" "ok=2 "
n218 1 n5_again "norm in 'the identifier again': 'Ä0001250' is not the identifier 0001250, so it is judged" \
  "mismatch=1" "written='Ä0001250'" "!the identifier again"
n218 0 n5_field "norm in 'is a term called that': 'Source é' is not called 'source', so the field word is set aside" \
  "not a label    : 1 pair" "mismatch=0"

# Two Hindi words that differ only in a vowel sign, and a Latin-1 file whose label lost a letter.
printf 'HP:0002008\tकि\n' >> "${MAP218}"
mkdir -p "${WORK}/n5_sign" "${WORK}/n5_lost"
printf '%s\n' 'id: "HP:0002008"' 'label: "कु"' > "${WORK}/n5_sign/a.yaml"
printf 'id: "HP:0002001"\nlabel: "Z\374rich fever"\n' > "${WORK}/n5_lost/a.yaml"
n218 1 n5_sign "labels: a vowel sign counts, two Hindi words that differ only in it are a MISMATCH" "mismatch=1"
n218 4 n5_lost "labels: a right label in a Latin-1 file is UNRESOLVED, not a false MISMATCH and not OK" \
  "mismatch=0" "unresolved=1 " "label-has-unreadable-characters" "files not UTF-8: 1"
N218_FLAGS="--tolerate-unresolved" n218 4 n5_lost "labels: --tolerate-unresolved does not forgive a label nobody could read" "!OK-WITH-UNRESOLVED"

# 6 — space around an identifier inside its quotes (a space, a no-break space, a
# zero-width space) is not part of the identifier: stripped, and the pair is judged.
# Space inside the identifier is as it was: no pair.
c6_sample() { # <kind> <pad>
  local p="$2" w='Radical Cystoprostatectomy'
  case "$1" in
    json)   printf '{"id": "%sNCIT:C5189%s", "label": "%s"}\n' "$p" "$p" "$w" ;;
    py)     printf 'd = {"id": "%sNCIT:C5189%s", "label": "%s"}\n' "$p" "$p" "$w" ;;
    pycall) printf 'c = ontologyClass("%sNCIT:C5189%s", "%s")\n' "$p" "$p" "$w" ;;
    java)   printf 'class A { Object a = ontologyClass("%sNCIT:C5189%s", "%s"); }\n' "$p" "$p" "$w" ;;
    javab)  printf 'class A { Object a = b.setId("%sNCIT:C5189%s").setLabel("%s"); }\n' "$p" "$p" "$w" ;;
    kt)     printf 'val a = ontologyClass("%sNCIT:C5189%s", "%s")\n' "$p" "$p" "$w" ;;
    rs)     printf 'fn f() { let d = HpoTermData::from_str("%sNCIT:C5189%s", "%s", "x"); }\n' "$p" "$p" "$w" ;;
    rsfield) printf 'fn f() -> T {\n    T {\n        id: "%sNCIT:C5189%s".to_string(),\n        label: "%s".to_string(),\n    }\n}\n' "$p" "$p" "$w" ;;
    ts)     printf "const c = ontologyClass('%sNCIT:C5189%s', '%s');\n" "$p" "$p" "$w" ;;
    tsobj)  printf "const o = { id: '%sNCIT:C5189%s', label: '%s' };\n" "$p" "$p" "$w" ;;
    yaml)   printf 'id: "%sNCIT:C5189%s"\nlabel: "%s"\n' "$p" "$p" "$w" ;;
    yamlsq) printf "id: '%sNCIT:C5189%s'\nlabel: '%s'\n" "$p" "$p" "$w" ;;
    tsv)    printf 'id\tlabel\n"%sNCIT:C5189%s"\t%s\n' "$p" "$p" "$w" ;;
  esac
}
SP=" "; NB="$(printf '\302\240')"; ZW="$(printf '\342\200\213')"
for kind in json:json py:py pycall:py java:java javab:java kt:kt rs:rs rsfield:rs ts:ts tsobj:ts yaml:yaml yamlsq:yaml tsv:tsv; do
  k="${kind%%:*}"; ext="${kind##*:}"; miss=""
  for padname in SP NB ZW; do
    eval "pad=\${$padname}"
    mkdir -p "${WORK}/c6_${k}_${padname}"
    c6_sample "$k" "$pad" > "${WORK}/c6_${k}_${padname}/a.${ext}"
    run_tool --offline-map "${MAP218}" "${WORK}/c6_${k}_${padname}"; rc=$?
    if [ $rc -ne 1 ] || hasnt "${WORK}/out" "mismatch=1" || hasnt "${WORK}/out" "NCIT:C5189  written='Radical Cystoprostatectomy'" \
       || has "${WORK}/out" "unlabelled ids"; then miss="${miss} ${padname}(exit ${rc})"; fi
  done
  if [ -z "$miss" ]; then ok "padding: ${k} (.${ext}): space, no-break and zero-width space around the identifier are stripped, the pair is judged"
  else bad "padding: ${k} (.${ext}) not judged with:${miss}" "${WORK}/out"; fi
done
mkdir -p "${WORK}/c6_inside"
printf '%s\n' 'id: "NCIT:C5 189"' 'label: "Radical Cystoprostatectomy"' > "${WORK}/c6_inside/a.yaml"
printf '%s\n' 'x = {"id": "NCIT:C5 189", "label": "Radical Cystoprostatectomy"}' > "${WORK}/c6_inside/b.py"
n218 3 c6_inside "padding: a space INSIDE the identifier is as before, no pair" "!mismatch=1" "EMPTY SCAN"

# 7 — --tolerate-unresolved forgives lookups that did not answer and unknown prefixes.
# An identifier the service says does not exist (OLS4: no such term; the offline map's
# __NOTFOUND__) is not forgiven: exit 4.
cat >> "${MAP218}" <<'M'
HP:0002010	__ERROR__
HP:0002011	__NOTFOUND__
M
mkdir -p "${WORK}/t7_nf" "${WORK}/t7_err" "${WORK}/t7_unk" "${WORK}/t7_mixed" "${WORK}/t7_mm"
printf '%s\n' 'id: "HP:0002011"' 'label: "Zirli bloom"' 'x:' '  id: "HP:0001250"' '  label: "Seizure"' > "${WORK}/t7_nf/a.yaml"
printf '%s\n' 'id: "HP:0002010"' 'label: "Zirli bloom"' 'x:' '  id: "HP:0001250"' '  label: "Seizure"' > "${WORK}/t7_err/a.yaml"
printf '%s\n' 'id: "ZZZNOTANONTOLOGY:12345"' 'label: "Zirli bloom"' 'x:' '  id: "HP:0001250"' '  label: "Seizure"' > "${WORK}/t7_unk/a.yaml"
cat "${WORK}/t7_nf/a.yaml" "${WORK}/t7_unk/a.yaml" | grep -v '^x:\|^  ' > "${WORK}/t7_mixed/a.yaml"
cat "${WORK}/t7_nf/a.yaml" > "${WORK}/t7_mm/a.yaml"; printf '%s\n' 'y:' '  id: "NCIT:C5189"' '  label: "Radical Cystoprostatectomy"' >> "${WORK}/t7_mm/a.yaml"
N218_FLAGS="--tolerate-unresolved" n218 4 t7_nf "tolerate: an identifier the service says does not exist is NOT forgiven -> exit 4" \
  "reason=term-not-found-in-ols4" "VERDICT CANNOT-DETERMINE" "!OK-WITH-UNRESOLVED" "unresolved=1 "
N218_FLAGS="" n218 4 t7_nf "tolerate off: the same file is exit 4 as before" "VERDICT CANNOT-DETERMINE"
N218_FLAGS="--tolerate-unresolved" n218 0 t7_err "tolerate: a lookup that did not answer is forgiven (exit 0, still reported)" \
  "reason=simulated-lookup-failure" "OK-WITH-UNRESOLVED" "unresolved=1 "
N218_FLAGS="--tolerate-unresolved" n218 0 t7_unk "tolerate: an unknown prefix is forgiven (exit 0, still reported)" \
  "reason=unknown-prefix:ZZZNOTANONTOLOGY" "OK-WITH-UNRESOLVED"
N218_FLAGS="--tolerate-unresolved" n218 4 t7_mixed "tolerate: one forgiven and one not forgiven -> exit 4" \
  "reason=unknown-prefix" "reason=term-not-found-in-ols4" "!OK-WITH-UNRESOLVED"
N218_FLAGS="--tolerate-unresolved" n218 1 t7_mm "tolerate: a mismatch still outranks it -> exit 1" "mismatch=1"
run_tool --no-network --tolerate-unresolved "${WORK}/t7_err"; rc=$?
if [ $rc -eq 0 ] && has "${WORK}/out" "OK-WITH-UNRESOLVED" && has "${WORK}/out" "network-disabled"; then
  ok "tolerate: no network (every lookup failed to answer) is forgiven, exit 0"
else bad "tolerate: --no-network should be forgiven (got exit ${rc})" "${WORK}/out"; fi

# 9 — a pipe, socket or device is never opened: opening one can wait for ever. No such file
# is made here (one hung a run and could not be stopped). The type is FAKED: with
# OTV_TEST_NOT_REGULAR=<name start> the tool is told that file is a named pipe. The tool's
# own check for a real one is the same call, os.stat(path), and is not exercised by this case.
mkdir -p "${WORK}/f9"
printf '%s\n' 'id: "HP:0001250"' 'label: "Seizure"' > "${WORK}/f9/ok.yaml"
printf '%s\n' 'id: "NCIT:C5189"' 'label: "Radical Cystoprostatectomy"' > "${WORK}/f9/pipe-looking.yaml"
OTV_TEST_NOT_REGULAR=pipe-looking n218 4 f9 "not a regular file: in a folder it is never opened, a file NOT read -> exit 4" \
  "files NOT read : 1" "pipe-looking.yaml  (not a regular file" "mismatch=0" "ok=1 " "!Radical Cystoprostatectomy" \
  "json:\"pipe-looking.yaml\"" "!VERDICT OK"
OTV_TEST_NOT_REGULAR=pipe-looking n218 4 f9/pipe-looking.yaml "not a regular file: named directly it is never opened either (exit 4, not EMPTY SCAN)" \
  "files NOT read : 1" "pipe-looking.yaml  (not a regular file" "!EMPTY SCAN" "!Radical Cystoprostatectomy"
OTV_TEST_NOT_REGULAR=pipe-looking N218_FLAGS="--tolerate-unresolved" n218 4 f9 "not a regular file: --tolerate-unresolved does not forgive it" \
  "files NOT read : 1" "!OK-WITH-UNRESOLVED"
n218 1 f9 "not a regular file: control, the same folder without the fake type is read, and the mismatch is found" "mismatch=1"

# 8 — a crash is never exit 1. An exception inside one file: that file is NOT read, with the
# class name of the exception, and the run goes on. An exception anywhere else, or an
# offline map that cannot be read: one line on stderr, exit 2, no traceback, nothing of
# any file's content. The crashes are made by test hooks (OTV_TEST_CRASH=file:<name> or main).
mkdir -p "${WORK}/x8"
printf '%s\n' 'id: "HP:0001250"' 'label: "Seizure"' > "${WORK}/x8/ok.yaml"
printf '%s\n' 'id: "NCIT:C5189"' 'label: "Radical Cystoprostatectomy"' > "${WORK}/x8/boom.yaml"
OTV_TEST_CRASH=file:boom.yaml n218 4 x8 "crash in one file: that file is NOT read with the exception's class name, the run goes on -> exit 4" \
  "files NOT read : 1" "boom.yaml  (exception: RuntimeError)" "ok=1 " "VERDICT CANNOT-DETERMINE" "!Traceback" "!Radical Cystoprostatectomy" "!test hook" \
  "json:\"exception: RuntimeError\""
mkdir -p "${WORK}/x8b"
cp "${WORK}/x8/boom.yaml" "${WORK}/x8b/boom.yaml"
printf '%s\n' 'id: "NCIT:C5189"' 'label: "Radical Cystoprostatectomy"' > "${WORK}/x8b/bad.yaml"
OTV_TEST_CRASH=file:boom.yaml n218 1 x8b "crash in one file: a mismatch found in another file is still exit 1" "mismatch=1" "boom.yaml  (exception: RuntimeError)"
OTV_TEST_CRASH=main n218 2 x8 "crash elsewhere: exit 2, one line, no traceback, no verdict" \
  "internal error (RuntimeError)" "!Traceback" "!SUMMARY" "!Radical" "!files read"
if [ "$(wc -l < "${WORK}/out" | tr -d ' ')" = 1 ]; then ok "crash elsewhere: the output is one line"
else bad "crash elsewhere: the output should be one line" "${WORK}/out"; fi
printf 'HP:0001250\tSeiz\xff\xfeure\n' > "${WORK}/badmap.tsv"
run_tool --offline-map "${WORK}/badmap.tsv" "${WORK}/x8"; rc=$?
if [ $rc -eq 2 ] && has "${WORK}/out" "cannot read --offline-map file" && hasnt "${WORK}/out" "Traceback" && hasnt "${WORK}/out" "VERDICT" \
   && [ "$(wc -l < "${WORK}/out" | tr -d ' ')" = 1 ]; then
  ok "offline map that does not decode: one line on stderr, exit 2, no traceback"
else bad "offline map that does not decode should be exit 2 with one line (got exit ${rc})" "${WORK}/out"; fi
cp "${MAP218}" "${WORK}/lockedmap.tsv"; chmod 000 "${WORK}/lockedmap.tsv"
if [ ! -r "${WORK}/lockedmap.tsv" ]; then      # root reads everything: then there is nothing to test
  run_tool --offline-map "${WORK}/lockedmap.tsv" "${WORK}/x8"; rc=$?
  if [ $rc -eq 2 ] && has "${WORK}/out" "cannot read --offline-map file" && hasnt "${WORK}/out" "Traceback"; then
    ok "offline map that cannot be opened: exit 2, no traceback"
  else bad "offline map that cannot be opened should be exit 2 (got exit ${rc})" "${WORK}/out"; fi
fi
chmod 600 "${WORK}/lockedmap.tsv"

# 10 — the manual. Its example output is the program's own output: the first example
# runs `./ontology-term-validate.sh examples/mismatch`, a path that exists, and what
# follows it in the manual is compared with a real run. Only the resolver line differs,
# since this run uses an offline map and the manual shows the live service.
README218=""; EX218=""
for c in "${HERE}/README.md" "${HERE}/../../artifacts/validator-release/README.md"; do
  if [ -f "$c" ]; then README218="$c"; break; fi
done
for c in "${HERE}/examples" "${HERE}/../../artifacts/validator-release/examples"; do
  if [ -d "$c/mismatch" ]; then EX218="$c"; break; fi
done
if [ -n "${README218}" ] && [ -n "${EX218}" ]; then
  awk '/^\$ \.\/ontology-term-validate\.sh examples\/mismatch$/{f=1;next} f&&/^```$/{exit} f' "${README218}" > "${WORK}/readme_sample.txt"
  printf 'NCIT:C5189\tBreast Extraskeletal Osteosarcoma\nNCIT:C51899\tRadical Cystoprostatectomy\n' > "${WORK}/ex_map.tsv"
  run_tool --offline-map "${WORK}/ex_map.tsv" "${EX218}/mismatch"; rc=$?
  sed 's#^resolver       : offline-map$#resolver       : https://www.ebi.ac.uk/ols4/api#' "${WORK}/out" > "${WORK}/ex_real.txt"
  if [ $rc -eq 1 ] && [ -s "${WORK}/readme_sample.txt" ] && cmp -s "${WORK}/readme_sample.txt" "${WORK}/ex_real.txt"; then
    ok "README: the example output, as printed, is what the tool prints for examples/mismatch (exit 1)"
  else
    bad "README: the example output is not what the tool prints for examples/mismatch (exit ${rc})" "${WORK}/out"
    diff "${WORK}/readme_sample.txt" "${WORK}/ex_real.txt" | sed 's/^/        | diff: /'
  fi
  run_tool --offline-map "${MAP218}" "${EX218}/clean"; rc=$?
  if [ $rc -eq 0 ] && has "${WORK}/out" "pairs=3"; then ok "README: examples/clean exits 0 with the three pairs"
  else bad "README: examples/clean should exit 0 with pairs=3 (got exit ${rc})" "${WORK}/out"; fi
else
  bad "README: the manual or its examples were not found beside the selftest, so the example output was not compared" "${WORK}/out"
fi
# END-218

# ── LONG RUNS, LOST CHARACTERS, SIGNS THAT ARE NO LETTERS ─────────────────────
# run_limited <seconds> <tool args...>   like run_tool, with a time limit. Exit 142 means the
# limit was reached. perl's alarm ends the tool script; it cannot end the Python the script
# started, so the same number of CPU seconds is also set with ulimit, which the kernel
# enforces on every process of the run. Nothing is left running after a hang.
run_limited() {
  local secs="$1"; shift
  ( ulimit -t $((secs + 2)) 2>/dev/null
    perl -e 'alarm shift; exec @ARGV' "$secs" "${TOOL}" "$@" ) > "${WORK}/out" 2>&1
  return $?
}

# r2 <exit-or-"any"> <dir> <name> <seconds> <needle>...   same needles as n218, with a limit
r2() {
  local want="$1" dir="$2" name="$3" secs="$4" miss="" n; shift 4
  run_limited "$secs" --offline-map "${MAP218}" "${WORK}/${dir}"; local rc=$?
  if [ "$want" = any ]; then
    case "$rc" in 0|1|3|4) ;; *) miss="exit ${rc} (limit ${secs}s)" ;; esac
  else
    [ $rc -eq "$want" ] || miss="exit ${rc}, wanted ${want}"
  fi
  for n in "$@"; do
    case "$n" in
      '!'*) hasnt "${WORK}/out" "${n#!}" || miss="${miss}; has '${n#!}'" ;;
      *)    has   "${WORK}/out" "$n"     || miss="${miss}; lacks '$n'" ;;
    esac
  done
  if [ -z "$miss" ]; then ok "$name"; else bad "$name (${miss})" "${WORK}/out"; fi
}

# 1 — a long run of spaces after an identifier took the pattern for a YAML `id:` line
# longer than the run is long squared: 20,000 spaces, then one more character.
for ext in yaml json md txt proto rst; do
  mkdir -p "${WORK}/r2_pad_${ext}"
  python3 - "${WORK}/r2_pad_${ext}/t.${ext}" <<'PY'
import sys
open(sys.argv[1], "w").write("- id: HP:0001250" + " " * 20000 + "x\n")
PY
  r2 any "r2_pad_${ext}" "20,000 spaces after an identifier in a .${ext} file end in 10 s" 10 "VERDICT"
done
mkdir -p "${WORK}/r2_pad_ok"
python3 - "${WORK}/r2_pad_ok" <<'PY'
import sys
d = sys.argv[1]
open(d + "/a.yaml", "w").write("- id: HP:0001250" + " " * 500 + "\n  label: Seizure\n")
open(d + "/b.yaml", "w").write('- id: "MONDO:0007947"   # x\n  label: Marfan syndrome\n')
open(d + "/c.yaml", "w").write("- id: 'NCIT:C5189' ,\n  label: Breast Extraskeletal Osteosarcoma\n")
PY
r2 0 r2_pad_ok "control, a padded id: line and the closing marks are still read" 10 "pairs=3" "ok=3 " "files read     : 3"

# 2 — a name that lost a character is never OK. U+FFFD is no letter, so `Micro<FFFD>cephaly`
# used to compare equal to `Microcephaly` and read OK. It is judged before any comparison.
# Where a pair has a second label that is whole, that one is judged.
printf 'HP:0000252\tMicrocephaly\tSmall head\n' >> "${MAP218}"
for d in r2_lost_mid r2_lost_end r2_alt_ok r2_alt_bad r2_alt_both r2_alt_first; do mkdir -p "${WORK}/${d}"; done
python3 - "${WORK}" <<'PY'
import sys
w = sys.argv[1]
def put(name, text):
    with open(w + "/" + name, "wb") as fh:
        fh.write(text.encode("latin-1"))
put("r2_lost_mid/t.yaml", 'id: "HP:0000252"\nlabel: "Micro\xe9cephaly"\n')
put("r2_lost_end/t.yaml", 'id: "HP:0000252"\nlabel: "Microcephaly \xe9"\n')
put("r2_alt_ok/a.rs", 'fn f() { let x = row("Micro\xe9cephaly", "HP:0000252", "Microcephaly"); }\n')
put("r2_alt_bad/a.rs", 'fn f() { let x = row("Micro\xe9cephaly", "HP:0000252", "Marfan syndrome"); }\n')
put("r2_alt_both/a.rs", 'fn f() { let x = row("Micro\xe9cephaly", "HP:0000252", "Small h\xe9ad"); }\n')
put("r2_alt_first/a.rs", 'fn f() { let x = row("Microcephaly", "HP:0000252", "Micro\xe9"); }\n')
PY
n218 4 r2_lost_mid "'Micro<byte E9>cephaly' in a Latin-1 file is UNRESOLVED (exit 4), no longer OK" \
  "unresolved=1 " "label-has-unreadable-characters" "ok=0 " "mismatch=0" "!VERDICT OK"
n218 4 r2_lost_end "'Microcephaly <byte E9>' in a Latin-1 file is UNRESOLVED (exit 4), no longer OK" \
  "unresolved=1 " "label-has-unreadable-characters" "ok=0 " "!VERDICT OK"
n218 0 r2_alt_ok "a damaged label with a whole second label that matches: the whole one is judged (OK)" \
  "ok=1 " "unresolved=0"
n218 1 r2_alt_bad "a damaged label with a whole second label that is wrong: the whole one is judged (MISMATCH)" \
  "mismatch=1" "written='Marfan syndrome'"
n218 4 r2_alt_both "both labels damaged: UNRESOLVED" "unresolved=1 " "ok=0 "
n218 0 r2_alt_first "control, the first label is whole and right and the second is damaged: OK" "ok=1 "

# 3 — signs that are no letters. The trade and service mark signs are dropped before NFKC
# (which would turn them into the letters TM and SM); the variation selectors, U+034F and
# U+180B to U+180D are marks that pick a glyph and are no part of a name. A raised digit is
# a digit: `cm²` and `cm³` are different names, so a footnote mark on a name is a MISMATCH.
printf 'HP:Imag98\tArea in cm²\nHP:Imag99\tZirli bloom\n' >> "${MAP218}"
for d in r2_sign_ok r2_sign_note r2_sign_cm r2_sign_hindi; do mkdir -p "${WORK}/${d}"; done
python3 - "${WORK}" <<'PY'
import sys
w = sys.argv[1]
def pairs(items):
    return "".join('id: "%s"\nlabel: "%s"\n' % (i, l) for i, l in items)
ok = [("HP:0001250", "Seizure\u2122"), ("MONDO:0007947", "Marfan syndrome\u2120"),
      ("HP:0000252", "Micro\ufe0fcephaly"), ("NCIT:C51899", "Radical\u034f Cystoprostatectomy"),
      ("NCIT:C5189", "Breast Extraskeletal Osteosarcoma\U000e0100"), ("HP:Imag99", "Zirli\u180b bloom\u180d")]
open(w + "/r2_sign_ok/a.yaml", "w", encoding="utf-8").write(pairs(ok))
open(w + "/r2_sign_note/a.yaml", "w", encoding="utf-8").write(pairs([("HP:0000252", "Microcephaly\u00b9")]))
open(w + "/r2_sign_cm/a.yaml", "w", encoding="utf-8").write(pairs([("HP:Imag98", "Area in cm\u00b3")]))
PY
n218 0 r2_sign_ok "™ and ℠, U+FE0F, U+034F, U+E0100 and U+180B/180D on a name are no part of the name: all OK" \
  "ok=6 " "mismatch=0" "unresolved=0"
n218 1 r2_sign_note "'Microcephaly¹' stays a MISMATCH (a raised digit is a digit)" "mismatch=1" "written='Microcephaly¹'"
n218 1 r2_sign_cm "'Area in cm³' against 'Area in cm²' is a MISMATCH" "mismatch=1"

# 4 — the left-to-right and right-to-left marks (U+200E, U+200F) around an identifier are
# padding, like the zero-width space. The same sample kinds as the padding cases above.
LRM="$(printf '\342\200\216')"; RLM="$(printf '\342\200\217')"
for kind in json:json py:py pycall:py java:java javab:java kt:kt rs:rs rsfield:rs ts:ts tsobj:ts yaml:yaml yamlsq:yaml tsv:tsv; do
  k="${kind%%:*}"; ext="${kind##*:}"; miss=""
  for padname in LRM RLM; do
    eval "pad=\${$padname}"
    mkdir -p "${WORK}/r2_${k}_${padname}"
    c6_sample "$k" "$pad" > "${WORK}/r2_${k}_${padname}/a.${ext}"
    run_tool --offline-map "${MAP218}" "${WORK}/r2_${k}_${padname}"; rc=$?
    if [ $rc -ne 1 ] || hasnt "${WORK}/out" "mismatch=1" || hasnt "${WORK}/out" "NCIT:C5189  written='Radical Cystoprostatectomy'" \
       || has "${WORK}/out" "unlabelled ids"; then miss="${miss} ${padname}(exit ${rc})"; fi
  done
  if [ -z "$miss" ]; then ok "${k} (.${ext}): a left-to-right or right-to-left mark around the identifier is stripped, the pair is judged"
  else bad "${k} (.${ext}) not judged with:${miss}" "${WORK}/out"; fi
done

# ── LONG RUNS THAT HELD THE CHECKER, AND CLOSED OUTPUTS ───────────────────────
# One made-up file for each repaired place: a long run, and BEHIND it a wrong pair
# (MONDO:0007947 written 'Seizure'), which must still be found. The limit is 5 s.
# The sizes are the ones at which the old code needs far more than that: 20,000
# characters for h1 and h2, 80,000 for the others: most of those took 1 to 4 s at
# 20,000, so a case that small would have passed without the repair.
python3 - "${WORK}" <<'PY'
import sys
w = sys.argv[1]
y = "- id: MONDO:0007947\n  label: Seizure\n"
t = "const a = [{id: 'MONDO:0007947', label: 'Seizure'}];\n"
r = 'fn f() { oc("MONDO:0007947", "Seizure"); }\n'
n = 80000
files = {
    "h1/a.yaml": "- id: HP:0001250\n  label: Seizure" + " " * 20000 + "x\n" + y,
    "h1b/a.yaml": "- id: HP:0001250\n  label: Seizure" + " " * n + "x\n" + y,
    "h1n/a.yaml": "- id: HP:0001250\n  label: Disease\n  name: Seizure" + " " * n + "x\n" + y,
    "h2/a.ts": "//" + " " * 20000 + "HP:0001250 Seizure\n" + t,
    "h2b/a.ts": "const m = {\n 'HP:0001250': 'z', // Seizure" + " " * n + "x\n};\n" + t,
    "h3/a.ts": "x = " + "(/[" * (n // 3) + "\n" + t,
    "h4/a.ts": "x = `" + r'${\"}' * (n // 5) + "`;\n" + t,
    "h5/a.rs": "// " + '\\"' * (n // 2) + "\n" + r,
    "h6/a.yaml": "- id: HP:0001250\n  label: Seizure" + '\\"' * (n // 2) + "x\n" + y,
    "h7/a.rs": ("/*" + "x" * (n // 900 - 2)) * 900 + "\n" + r,
    "h8/a.rs": '"HP:0001250"' + " " * n + '"Seizure"\n' + r,
}
import os
for name, text in files.items():
    os.makedirs(w + "/r225_" + os.path.dirname(name), exist_ok=True)
    with open(w + "/r225_" + name, "w", encoding="utf-8") as fh:
        fh.write(text)
PY
while IFS='|' read -r h what; do
  run_limited 5 --offline-map "${MAP}" "${WORK}/r225_${h}"; rc=$?
  if [ $rc -eq 1 ] && has "${WORK}/out" "MONDO:0007947  written='Seizure'"; then
    ok "${h}: ${what}: ends in 5 s and the wrong pair behind it is found"
  else
    head -c 1500 "${WORK}/out" > "${WORK}/out.head"
    bad "${h}: ${what} (exit ${rc}, wanted 1 within 5 s)" "${WORK}/out.head"
  fi
done <<'L'
h1|blanks after a YAML label
h1b|80,000 blanks after a YAML label
h1n|80,000 blanks after a YAML name beside a category label
h2|blanks after // in a script
h2b|blanks inside the comment that labels a table key
h3|a line of (/[ in a script
h4|unclosed quotes inside ${} in a template
h5|escaped quotes in a Rust comment
h6|escaped quotes in a YAML value
h7|nested /* in Rust
h8|blanks between two Rust strings
L

# `// (ID)` after a table entry names an ID and no name: the comment is not the
# entry's label. A repair for long blanks once made it one, which turned a clean
# file into a MISMATCH and, beside another ID, an unread entry into an OK.
for ext in ts js md; do
  python3 - "${WORK}" "${ext}" <<'PY'
import os, sys
w, ext = sys.argv[1:]
colour = "const T = {\n  'HP:0001250': '#ff8800', // (HP:0001250)\n};\n"
other = "const T = {\n  'HP:0001250': 'Seizure', // (MONDO:0007947)\n};\n"
wrong = "const a = [{id: 'MONDO:0007947', label: 'Seizure'}];\n"
for kind, text in (("colour", colour), ("other", other), ("wrong", colour + other + wrong)):
    if ext == "md":
        text = "```ts\n" + text + "```\n"
    os.makedirs("%s/r225_%s_%s" % (w, kind, ext), exist_ok=True)
    with open("%s/r225_%s_%s/a.%s" % (w, kind, ext, ext), "w") as fh:
        fh.write(text)
PY
  miss=""
  for kind in colour other; do
    run_tool --offline-map "${MAP}" "${WORK}/r225_${kind}_${ext}"; rc=$?
    { [ $rc -eq 3 ] && has "${WORK}/out" "pairs=0"; } || miss="${miss} ${kind}(exit ${rc})"
  done
  if [ -z "$miss" ]; then ok ".${ext}: a table comment that is only '(ID)' is not read as the entry's label"
  else bad ".${ext}: a table comment that is only '(ID)' became a label:${miss}" "${WORK}/out"; fi
  run_tool --offline-map "${MAP}" "${WORK}/r225_wrong_${ext}"; rc=$?
  if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "pairs=1" \
     && has "${WORK}/out" "MONDO:0007947  written='Seizure'"; then
    ok ".${ext}: beside those comments the one wrong pair is the only pair"
  else bad ".${ext}: beside those comments only the wrong pair is a pair (exit ${rc})" "${WORK}/out"; fi
done

# The regex literal is read in one walk and has no length limit: a long one stays a
# literal, so the backtick inside it does not open a string that hides the pair behind.
mkdir -p "${WORK}/r225_long_rx"
python3 - "${WORK}/r225_long_rx/a.ts" <<'PY'
import sys
rx = "/" + "a" * 3000 + "[`]" + "b" * 3000 + "/g"
open(sys.argv[1], "w").write("const r = " + rx + ";\nconst a = [{id: 'MONDO:0007947', label: 'Seizure'}];\n")
PY
run_limited 5 --offline-map "${MAP}" "${WORK}/r225_long_rx"; rc=$?
if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=1" && has "${WORK}/out" "pairs=1" \
   && has "${WORK}/out" "MONDO:0007947  written='Seizure'"; then
  ok "a regex literal of 6,000 characters is still a literal: one pair, the one behind it"
else bad "a long regex literal is not read as a literal (exit ${rc})" "${WORK}/out"; fi

# A closed or broken output gives the code that open outputs give: never clean for a
# wrong pair, never "wrong" for a clean file. `gone` is a reader that has left before
# the tool writes (the tool starts a second later), so the result is not a race.
printf 'const a = [{id: "HP:0001250", label: "Seizure"}];\n' > "${WORK}/r225_clean.ts"
printf 'const a = [{id: "MONDO:0007947", label: "Seizure"}];\n' > "${WORK}/r225_wrong.ts"
r225_code() { # r225_code <open|gone|no-out|no-err|neither> <tool args...>  -> prints the exit code
  local how="$1"; shift
  case "$how" in
    open)    "${TOOL}" "$@" >/dev/null 2>&1; echo $? ;;
    gone)    { sleep 1; "${TOOL}" "$@" 2>/dev/null; echo $? > "${WORK}/r225.rc"; } | true; cat "${WORK}/r225.rc" ;;
    no-out)  ( "${TOOL}" "$@" >&- 2>/dev/null ); echo $? ;;
    no-err)  ( "${TOOL}" "$@" >/dev/null 2>&- ); echo $? ;;
    neither) ( "${TOOL}" "$@" >&- 2>&- ); echo $? ;;
    gone-err)  { sleep 1; "${TOOL}" "$@" 2>&1 >/dev/null; echo $? > "${WORK}/r225.rc"; } | true; cat "${WORK}/r225.rc" ;;
    gone-both) { sleep 1; "${TOOL}" "$@" 2>&1; echo $? > "${WORK}/r225.rc"; } | true; cat "${WORK}/r225.rc" ;;
  esac
}
for c in "a clean file|0|${WORK}/r225_clean.ts" "a wrong pair|1|${WORK}/r225_wrong.ts" "a usage error|2|${WORK}/r225_no_such_path"; do
  what="${c%%|*}"; rest="${c#*|}"; want="${rest%%|*}"; path="${rest#*|}"; got=""
  for how in open gone no-out no-err neither; do
    got="${got} ${how}=$(r225_code "$how" --offline-map "${MAP}" "$path")"
  done
  if [ "$got" = " open=${want} gone=${want} no-out=${want} no-err=${want} neither=${want}" ]; then
    ok "${what} exits ${want} with open, closed and abandoned outputs"
  else printf '%s\n' "got:${got}" > "${WORK}/out"; bad "${what}: the exit code must be ${want} whatever the outputs are" "${WORK}/out"; fi
done
# The same for standard error, with runs that do write to it: an unclosed quote
# above a record warns, and an unwritable --json says so.
mkdir -p "${WORK}/r225_warn_clean" "${WORK}/r225_warn_wrong"
printf 'k: "x\n---\nid: HP:0001250\nlabel: Seizure\n' > "${WORK}/r225_warn_clean/a.yaml"
printf 'k: "x\n---\nid: MONDO:0007947\nlabel: Seizure\n' > "${WORK}/r225_warn_wrong/a.yaml"
for c in "a clean file that warns|0|" "a wrong pair that warns|1|" "an unwritable --json|2|${WORK}/r225_no_dir/x.json"; do
  what="${c%%|*}"; rest="${c#*|}"; want="${rest%%|*}"; json="${rest#*|}"
  case "$want" in 1) dir="${WORK}/r225_warn_wrong" ;; *) dir="${WORK}/r225_warn_clean" ;; esac
  set -- --offline-map "${MAP}"; [ -z "$json" ] || set -- "$@" --json "$json"; set -- "$@" "$dir"
  "${TOOL}" "$@" 2>"${WORK}/r225.err" >/dev/null; got=""
  [ -s "${WORK}/r225.err" ] || got=" nothing-written-to-stderr"
  for how in open gone-err gone-both; do got="${got} ${how}=$(r225_code "$how" "$@")"; done
  if [ "$got" = " open=${want} gone-err=${want} gone-both=${want}" ]; then
    ok "${what} exits ${want} when nobody reads standard error"
  else printf '%s\n' "got:${got}" > "${WORK}/out"; bad "${what}: the exit code must be ${want} when nobody reads standard error" "${WORK}/out"; fi
done
rm -f "${WORK}/r225.json"
( "${TOOL}" --offline-map "${MAP}" --json "${WORK}/r225.json" "${WORK}/r225_wrong.ts" >&- 2>&- ); rc=$?
if [ $rc -eq 1 ] && has "${WORK}/r225.json" '"exit": 1'; then
  ok "--json is written with both outputs closed"
else bad "--json must be written with both outputs closed (exit ${rc})" "${WORK}/out"; fi

# ── network cases ────────────────────────────────────────────────────────────
echo ""
echo "── NETWORK CASES (live EBI OLS4) ────────────────────────────────────────"

net_up=0
if [ "${OFFLINE_ONLY}" -eq 1 ]; then
  echo "  SKIPPED BY REQUEST (--offline-only). The live-OLS4 cases below did NOT run;"
  echo "  the hermetic cases above do NOT prove the real resolver works."
  SKIP=4
else
  curl -sSf --max-time 20 \
    "https://www.ebi.ac.uk/ols4/api/ontologies/ncit/terms?obo_id=NCIT%3AC51899" \
    -o "${WORK}/probe.json" 2>"${WORK}/probe.err"
  probe_rc=$?
  if [ ${probe_rc} -eq 0 ] && has "${WORK}/probe.json" "Radical Cystoprostatectomy"; then
    net_up=1
  fi
fi

if [ ${net_up} -eq 1 ]; then
  # N1 — the REAL #451 defect, resolved live
  run_tool "${WORK}/451"; rc=$?
  if [ $rc -eq 1 ] && has "${WORK}/out" "ontology='Breast Extraskeletal Osteosarcoma'"; then
    ok "live: NCIT:C5189 + 'Radical Cystoprostatectomy' -> MISMATCH (exit 1)"
  else bad "live #451 case failed (got exit ${rc})" "${WORK}/out"; fi

  # N2 — the corrected identifier passes live
  run_tool "${WORK}/good"; rc=$?
  if [ $rc -eq 0 ] && has "${WORK}/out" "VERDICT OK"; then
    ok "live: NCIT:C51899 + 'Radical Cystoprostatectomy' -> OK (exit 0)"
  else bad "live good fixture failed (got exit ${rc})" "${WORK}/out"; fi

  # N3 — live nonexistent CURIE is UNRESOLVED, not OK
  run_tool "${WORK}/unresolved"; rc=$?
  if [ $rc -eq 4 ] && has "${WORK}/out" "unresolved=1" && has "${WORK}/out" "term-not-found-in-ols4"; then
    ok "live: NCIT:C99999999 -> UNRESOLVED (exit 4), not OK"
  else bad "live unresolved case failed (got exit ${rc})" "${WORK}/out"; fi

  # N4 — field words, asked of the live service: a swap of two real NCIT terms is
  # caught; a word that only names an imported property or an imported class is set aside.
  mkdir -p "${WORK}/nl_live"
  cat > "${WORK}/nl_live/t.py" <<'T'
v = [("NCIT:C48910", "source"), ("NCIT:C25683", "subject"), ("MONDO:0000001", "object"), ("HP:0001250", "title")]
T
  run_tool "${WORK}/nl_live"; rc=$?
  if [ $rc -eq 1 ] && has "${WORK}/out" "mismatch=2" && has "${WORK}/out" "not a label    : 2 pairs" && has "${WORK}/out" "ontology='Subject'"; then
    ok "live: swapped NCIT field-word terms are MISMATCH; 'object' beside MONDO and 'title' beside HP are set aside"
  else bad "live field-word case failed (got exit ${rc})" "${WORK}/out"; fi
elif [ "${OFFLINE_ONLY}" -eq 0 ]; then
  echo "  !! SKIPPED — EBI OLS4 is UNREACHABLE from this host."
  echo "  !! The four live cases did NOT run. This is not a pass."
  [ -s "${WORK}/probe.err" ] && sed 's/^/  !! /' "${WORK}/probe.err"
  SKIP=4
fi

echo ""
echo "SELFTEST SUMMARY pass=${PASS} fail=${FAIL} network-skipped=${SKIP}"
if [ ${FAIL} -gt 0 ]; then
  echo "SELFTEST RED — ${FAIL} case(s) failed"
  exit 1
fi
if [ ${SKIP} -gt 0 ] && [ "${OFFLINE_ONLY}" -eq 0 ]; then
  echo "SELFTEST INCOMPLETE — network cases skipped (OLS4 unreachable). Exit 3."
  exit 3
fi
if [ ${SKIP} -gt 0 ]; then
  echo "SELFTEST GREEN (HERMETIC ONLY) — live-OLS4 cases deliberately not run."
  exit 0
fi
echo "SELFTEST GREEN — all cases passed, including live OLS4"
exit 0
