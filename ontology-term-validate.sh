#!/usr/bin/env bash
# ontology-term-validate — identifier/label validation for ontology-backed terms.
#
#   ontology-term-validate.sh [options] <path> [<path>...]
#
# WHY THIS EXISTS
#   ga4gh/phenopacket-schema#451: the urothelial-carcinoma example wrote
#   `ontologyClass("NCIT:C5189", "Radical Cystoprostatectomy")`. NCIT:C5189 is
#   a real, syntactically valid identifier — it just means "Breast Extraskeletal
#   Osteosarcoma". The intended term is NCIT:C51899. Nothing in the build catches
#   that, because the identifier parses and the label is only a string.
#   That issue, filed by cmungall, suggests this check: "It may also be useful
#   to add identifier/label validation for ontology-backed example terms so
#   unrelated but syntactically valid identifiers are caught automatically."
#
# WHAT IT DOES
#   Finds (CURIE, label) pairs in a source tree (Java, Kotlin, Rust, YAML,
#   reStructuredText, JSON and more), resolves each CURIE against
#   EBI OLS4, and classifies each pair:
#     MISMATCH   — CURIE resolves, to a DIFFERENT label than the one written
#     UNRESOLVED — lookup failed / term not found / prefix not in OLS4, or a
#                  YAML label this reader cannot read (reason=value-not-read:
#                  an unclosed quote, text after it, a value on further lines)
#                  This is CANNOT-DETERMINE. It is never folded into OK.
#     OBSOLETE   — resolves and matches, but the term is deprecated (warning)
#     OK         — written label matches the current ontology label, or an
#                  exact synonym of it (SYNONYM is reported distinctly)
#
# EXIT CODES  (precedence: 2 > 3 > 1 > 4 > 0)
#   0  every pair checked and clean (>=1 pair scanned, no MISMATCH, no UNRESOLVED)
#   1  at least one MISMATCH            <- the #451 defect class
#   2  usage / environment error (no python3, bad path, bad option)
#   3  EMPTY SCAN — zero pairs found. UNKNOWABLE, not clean.
#   4  no MISMATCH but at least one UNRESOLVED — CANNOT-DETERMINE
#      (--tolerate-unresolved only forgives lookups that did not answer and
#       unknown prefixes, not an identifier the service says does not exist;
#       pairs still appear as UNRESOLVED, they are never reprinted or
#       recounted as OK)
#
# FAIL-CLOSED
#   A network failure, an HTTP error, an unparseable response, an unknown
#   prefix, and an empty scan all have their own spelling. None of them can
#   ever be mistaken for "I checked and it is fine".
#
# DATA CLASS
#   Reads source trees only. No patient-derived data. Network egress is to
#   EBI OLS4 (https://www.ebi.ac.uk/ols4/api), a free public read-only API:
#   no credentials, no cost.
#
# READ-ONLY
#   Never writes into the tree it scans.

set -uo pipefail
# NOTE: no `set -e`. And deliberately no `grep -q` on any pipe anywhere in this
# file or its selftest: grep exits at the first match, the producer takes
# SIGPIPE, and under `pipefail` a genuine match reads as a failure. That bug
# has been made and fixed more than once. Write to a file, then scan the file.

VERSION="1.6.0"

usage() {
  cat >&2 <<'USAGE'
usage: ontology-term-validate.sh [options] <path> [<path>...]

  <path>                  file or directory to scan (paths are reported
                          relative to the scan root, so no host paths leak)

options:
  --json <file>           also write a machine-readable JSON report
  --offline-map <file>    resolve from a local TSV (CURIE<TAB>label[<TAB>synonym|...[<TAB>obsolete]])
                          a 4th column reading `obsolete` sets the term's OLS4 is_obsolete flag
                          instead of the network. Hermetic; used by the selftest.
  --no-network            make every lookup fail. Proves fail-closed behaviour.
  --tolerate-unresolved   allow unresolved lookups (exit 0, still reported):
                          a lookup that did not answer, an unknown prefix.
                          An identifier the service says does not exist
                          (term-not-found-in-ols4) is not forgiven: exit 4.
                          Unread values and malformed TSV rows containing IDs
                          (value-not-read, row-not-read) still give exit 4
                          unless a mismatch takes precedence. Unpaired IDs
                          are counted separately. A file that cannot be read
                          gives exit 4 unless a mismatch takes precedence.
                          Otherwise no pairs gives exit 3.
  --timeout <seconds>     per-request timeout (default 25)
  --version               print version and exit
  -h, --help              this text
USAGE
}

JSON_OUT=""
OFFLINE_MAP=""
NO_NETWORK=0
TOLERATE=0
TIMEOUT=25
ROOTS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --json)                 JSON_OUT="${2:-}"; shift 2 || { usage; exit 2; } ;;
    --offline-map)          OFFLINE_MAP="${2:-}"; shift 2 || { usage; exit 2; } ;;
    --no-network)           NO_NETWORK=1; shift ;;
    --tolerate-unresolved)  TOLERATE=1; shift ;;
    --timeout)              TIMEOUT="${2:-}"; shift 2 || { usage; exit 2; } ;;
    --version)              echo "ontology-term-validate ${VERSION}"; exit 0 ;;
    -h|--help)              usage; exit 0 ;;
    --*)                    echo "ontology-term-validate: unknown option: $1" >&2; usage; exit 2 ;;
    *)                      ROOTS+=("$1"); shift ;;
  esac
done

if [ "${#ROOTS[@]}" -eq 0 ]; then usage; exit 2; fi
command -v python3 >/dev/null 2>&1 || { echo "ontology-term-validate: python3 not found" >&2; exit 2; }
for r in "${ROOTS[@]}"; do
  [ -e "$r" ] || { echo "ontology-term-validate: no such path: $r" >&2; exit 2; }
done

# A bad --timeout is a USAGE error (exit 2). Left to Python it raised an
# uncaught ValueError and exited 1, which this tool reserves for MISMATCH.
if ! [[ "${TIMEOUT}" =~ ^[0-9]+([.][0-9]+)?$ ]] || ! awk -v t="${TIMEOUT}" 'BEGIN { exit !(t > 0) }'; then
  echo "ontology-term-validate: --timeout must be a positive number of seconds, got: '${TIMEOUT}'" >&2
  usage; exit 2
fi

if [ -n "${OFFLINE_MAP}" ] && [ ! -f "${OFFLINE_MAP}" ]; then
  echo "ontology-term-validate: --offline-map file not found: ${OFFLINE_MAP}" >&2; exit 2
fi

export OTV_VERSION="${VERSION}"
export OTV_JSON="${JSON_OUT}"
export OTV_OFFLINE_MAP="${OFFLINE_MAP}"
export OTV_NO_NETWORK="${NO_NETWORK}"
export OTV_TOLERATE="${TOLERATE}"
export OTV_TIMEOUT="${TIMEOUT}"

python3 - "${ROOTS[@]}" <<'PY'
from collections import namedtuple
import bisect, codecs, io, json, os, re, stat, sys, time, unicodedata

VERSION      = os.environ["OTV_VERSION"]
JSON_OUT     = os.environ.get("OTV_JSON") or ""
OFFLINE_MAP  = os.environ.get("OTV_OFFLINE_MAP") or ""
NO_NETWORK   = os.environ.get("OTV_NO_NETWORK") == "1"
if not (NO_NETWORK or OFFLINE_MAP):
    import urllib.error, urllib.parse, urllib.request
TOLERATE     = os.environ.get("OTV_TOLERATE") == "1"
TIMEOUT      = float(os.environ.get("OTV_TIMEOUT") or 25)
OLS_BASE     = "https://www.ebi.ac.uk/ols4/api"

EXIT_OK, EXIT_MISMATCH, EXIT_USAGE, EXIT_EMPTY, EXIT_UNRESOLVED = 0, 1, 2, 3, 4



def _crashed(kind, error, trace):
    """An exception nobody handled: one line, exit 2, no traceback. Only the class
    is named: the message and the traceback can hold the text of a file."""
    if not issubclass(kind, Exception):
        sys.__excepthook__(kind, error, trace)
        return
    try:
        sys.stdout.flush()
    except Exception:
        pass
    sys.stderr.write("ontology-term-validate: internal error (%s); no VERDICT issued; exit %d\n"
                     % (kind.__name__, EXIT_USAGE))
    sys.stderr.flush()
    os._exit(EXIT_USAGE)


sys.excepthook = _crashed

# A closed or broken output must not change the verdict. With stdout
# closed, sys.stdout is None and its flush raised before the JSON was written; with
# stderr closed too the excepthook raised and Python's own 1 read as "wrong"; a
# reader that stopped early (`| head -1`, on either stream) gave 120. What cannot
# be written is dropped. Every verdict is in the exit code, and in the --json file.
for _fd, _name in ((1, "stdout"), (2, "stderr")):
    if getattr(sys, _name) is None:
        setattr(sys, _name, open(os.devnull, "w", encoding="utf-8"))


class _Pipe(io.FileIO):
    gone = False

    def write(self, data):
        if not self.gone:
            try:
                return super().write(data)
            except BrokenPipeError:
                self.gone = True
        return len(data)


for _fd, _name in ((1, "stdout"), (2, "stderr")):
    _was = getattr(sys, _name)
    if getattr(_was, "name", None) == "<%s>" % _name:
        setattr(sys, _name, io.TextIOWrapper(io.BufferedWriter(_Pipe(_fd, "w", closefd=False)),
                                             encoding=_was.encoding, errors=_was.errors,
                                             line_buffering=_was.line_buffering))

# --json is opened BEFORE anything is printed, and written BEFORE the VERDICT
# line. An unwritable path used to print "VERDICT OK — exit 0", then throw,
# then exit 1: the report and the exit code disagreed. Now it is exit 2, with
# no VERDICT line at all.
JSON_FH = None
if JSON_OUT:
    try:
        JSON_FH = open(JSON_OUT, "w", encoding="utf-8")
    except OSError as e:
        sys.stderr.write("ontology-term-validate: cannot write --json file %s: %s\n"
                         % (JSON_OUT, e.strerror or type(e).__name__))
        sys.exit(EXIT_USAGE)


def write_json(obj, **kw):
    if JSON_FH is None:
        return
    try:
        json.dump(obj, JSON_FH, **kw)
        JSON_FH.close()
    except (OSError, TypeError, ValueError) as e:
        sys.stderr.write("ontology-term-validate: failed writing --json file %s: %s\n"
                         % (JSON_OUT, type(e).__name__))
        sys.stderr.write("ontology-term-validate: no VERDICT issued — exit %d\n" % EXIT_USAGE)
        sys.exit(EXIT_USAGE)

# ── prefixes we know how to resolve ──────────────────────────────────────────
# Curated on purpose. A pair whose prefix is NOT here is reported as UNRESOLVED
# (reason=unknown-prefix) — visible, never silently dropped, never counted OK.
# value = OLS4 ontology id; None = "same as lowercased prefix".
PREFIX_ONTOLOGY = {
    "HP": "hp", "MONDO": "mondo", "NCIT": "ncit", "UBERON": "uberon",
    "EFO": "efo", "GENO": "geno", "SO": "so", "ECO": "eco", "CHEBI": "chebi",
    "CL": "cl", "PATO": "pato", "UO": "uo", "MAXO": "maxo", "GO": "go",
    "MP": "mp", "DOID": "doid", "NCBITAXON": "ncbitaxon", "SNOMED": "snomed",
    "OBI": "obi", "OGMS": "ogms", "VO": "vo",
    "ORDO": "ordo", "OMIT": "omit", "SYMP": "symp", "HANCESTRO": "hancestro",
    "CHMO": "chmo", "IAO": "iao", "BFO": "bfo", "RO": "ro", "OPMI": "opmi",
    "BTO": "bto", "CMO": "cmo", "SCTID": "snomed", "OBA": "oba", "FMA": "fma",
    "MMO": "mmo", "VT": "vt", "ZP": "zp", "XAO": "xao", "OGG": "ogg",
    # Food, environment, microbiology, plants and ecology. Added after a run on a
    # culture-media knowledge base left 2,795 pairs unjudged for want of them.
    # Each was read back from OLS4 as a served ontology before being added.
    "FOODON": "foodon", "ENVO": "envo", "MICRO": "micro", "PO": "po",
    "AGRO": "agro", "PCO": "pco", "ECOCORE": "ecocore",
}
# Some prefixes are written one way and indexed in OLS4 under another.
CURIE_PREFIX_ALIAS = {"SCTID": "SNOMED", "NCBITAXON": "NCBITaxon"}
FILE_EXTS = (".obo", ".tsv", ".java", ".rst", ".yaml", ".yml", ".json", ".md", ".txt", ".py",
             ".proto", ".kt", ".ts", ".js", ".rs", ".tsx", ".jsx", ".mjs", ".cjs",
             ".mts", ".cts", ".mdx", ".markdown")
YAML_EXTS = (".yaml", ".yml")   # matched in any letter case; the others are not
SKIP_DIRS = {".git", "target", "build", "node_modules", ".gradle", ".idea",
             "__pycache__", ".mvn", "dist", "venv", ".venv"}

CURIE_RE = r"[A-Za-z][A-Za-z0-9]*[:_][A-Za-z0-9][A-Za-z0-9\.\-]*"
# Space around an identifier inside its quotes is not part of the identifier:
# white space of any kind (a no-break space too), the zero-width characters and the
# left-to-right and right-to-left marks, which str.strip() leaves alone.
# Space INSIDE the identifier is not allowed for.
_PADCH = "\u200b\u200c\u200d\u200e\u200f\u2060\ufeff"
_PAD = "[\\s" + _PADCH + "]*"


def _ltrim(s):
    n = 0
    while n < len(s) and (s[n].isspace() or s[n] in _PADCH):
        n += 1
    return s[n:]


def _trim(s):
    s = _ltrim(s)
    n = len(s)
    while n and (s[n - 1].isspace() or s[n - 1] in _PADCH):
        n -= 1
    return s[:n]


def _unpad(s, rx=None):
    """s without the space around it, when what is left is an identifier; else s."""
    t = _trim(s)
    return t if t != s and re.fullmatch(rx or CURIE_RE, t) else s


# Java:  ontologyClass("NCIT:C5189", "Radical Cystoprostatectomy")
RE_ONTCLASS = re.compile(r'\(\s*"(' + _PAD + CURIE_RE + _PAD + r')"\s*,\s*"([^"]{1,200})"\s*\)')
# Java builder: .setId("X") ... .setLabel("Y")
RE_SETIDLBL = re.compile(r'setId\(\s*"(' + _PAD + CURIE_RE + _PAD + r')"\s*\)'
                         r'\s*(?:\.\s*){0,2}setLabel\(\s*"([^"]{1,200})"\s*\)')
# YAML / RST literal blocks:  id: "NCIT:C5189"  then a nearby  label: "..."
# The key may be the first of a list item:  - id: "NCIT:C5189". That is the
# commonest YAML layout, and it was not read at all until a real file showed it
# (one public knowledge graph's source: 32,783 `- id:` lines against 225 plain ones).
RE_YAML_ID  = re.compile(r'^\s*(?:-\s+)?["\']?id["\']?\s*:\s*["\']?' + _PAD + '(' + CURIE_RE + r')' + _PAD + r'(?:["\']\s*)?(?:[}\]]\s*)?(?:,\s*)?(?:#.*)?$')
RE_YAML_LBL = re.compile(r'^\s*(?:-\s+)?["\']?label["\']?\s*:\s*((?:.*\S)?)\s*$')
RE_YAML_NAME = re.compile(r'^\s*(?:-\s+)?["\']?name["\']?\s*:\s*((?:.*\S)?)\s*$')
RE_YAML_ITEM_KEY = re.compile(r'^(\s*)-(\s+)["\']?[A-Za-z_][A-Za-z0-9_\-]*["\']?\s*:(?:\s|$)')
# A YAML document marker: `---` or `...` followed by a space or the end of the
# line (`--- # note`, `--- !tag`).
RE_YAML_DOC = re.compile(r"(?:---|\.\.\.)(?:\s|$)")
# A quoted value may end a flow collection, optionally followed by a comma.
_YAML_QUOTE_TAIL = r'\s*[}\]]?\s*,?\s*(?:#.*)?'
_YAML_DQ = re.compile(r'"((?:[^"\\]|\\.)*)"' + _YAML_QUOTE_TAIL)
_YAML_SQ = re.compile(r"'((?:[^']|'')*)'" + _YAML_QUOTE_TAIL)
_YAML_DQ_CLOSES = re.compile(r'"(?:[^"\\]|\\.)*"')   # opens and closes on one line
_YAML_DQ_TAIL = re.compile(_YAML_QUOTE_TAIL)
_YAML_COMMENT = re.compile(r"(?:^|(?<!\s)\s+)#.*$")             # in a plain value
_YAML_BLOCK = re.compile(r"[|>][+\-0-9]*(?:\s+#.*)?")     # `|` and `>-`: the value is below
class Unread:
    """A value that was written and could not be read as YAML reads it: `raw` is
    what stands on its first line. It is never judged; its pair is UNRESOLVED."""
    def __init__(self, raw):
        self.raw = raw


UNREAD_PAIRS = []   # (curie, the value's first line, relpath, lineno)
_YAML_ESC = re.compile(r'\\(?:u([0-9A-Fa-f]{4})|U([0-9A-Fa-f]{8})|x([0-9A-Fa-f]{2})|(.))')
# Every one-character escape of YAML 1.2 (section 5.7); the second "\t" key is a
# backslash before a real tab.
_YAML_ESC_CHAR = {"0": "\0", "a": "\a", "b": "\b", "t": "\t", "\t": "\t", "n": "\n",
                  "v": "\v", "f": "\f", "r": "\r", "e": "\x1b", " ": " ", '"': '"',
                  "/": "/", "\\": "\\", "N": "\u0085", "_": "\u00a0",
                  "L": "\u2028", "P": "\u2029"}


def _yaml_unescape(e):
    """The text one _YAML_ESC match stands for; an unknown escape is left as written."""
    code = e.group(1) or e.group(2) or e.group(3)
    if code:
        try:
            return chr(int(code, 16))
        except (ValueError, OverflowError):
            return e.group(0)
    return _YAML_ESC_CHAR.get(e.group(4), e.group(0))


def _yaml_scalar(v):
    """The value written after `key:`, as YAML reads it for the three plain cases.
    A double-quoted scalar loses its quotes and has its escapes decoded (\\u03B1
    is one character, not six); a single-quoted one loses its quotes and reads ''
    as one apostrophe; a comment after either is not part of the value. A plain
    one ends where a comment starts (a `#` after a blank), and loses a trailing
    quote and comma as the reader always did. The caller has already set apart a
    quoted value that does not end with its closing quote."""
    m = _YAML_DQ.fullmatch(v)
    if m:
        return _YAML_ESC.sub(_yaml_unescape, m.group(1))
    m = _YAML_SQ.fullmatch(v)
    if m:
        return m.group(1).replace("''", "'")
    v = _YAML_COMMENT.sub("", v)
    t = v.rstrip()
    if t.endswith(","):
        t = t[:-1].rstrip()
    if t.endswith(('"', "'")):
        t = t[:-1]
    return v if "\n" in t else t


def _yaml_dq_lines(lines, j, col, ind):
    """A double-quoted value that does not close on the line it starts on, read
    to its closing quote and folded as YAML folds it: a line break becomes a
    space, each empty line a newline, and a backslash at the end of a line joins
    the two. lines[j][col] is the opening quote; `ind` is the column of its key.
    -> the value, or None: no closing quote, a line that is not indented past
    the key (so another key or document), or more text after the quote."""
    out, keep = [], 0       # out[:keep] is what trimming before a break leaves
    line, i = lines[j], col + 1
    while True:
        joined = False
        while i < len(line):
            ch = line[i]
            if ch == '"':
                return "".join(out) if _YAML_DQ_TAIL.fullmatch(line, i + 1) else None
            if ch == "\\":
                e = _YAML_ESC.match(line, i)
                if not e:           # nothing after it: an escaped line break
                    joined = True
                    break
                out.append(_yaml_unescape(e))
                i, keep = e.end(), len(out)
                continue
            out.append(ch)
            if ch not in " \t":
                keep = len(out)
            i += 1
        if not joined:
            del out[keep:]
        empty, j = 0, j + 1
        while j < len(lines) and not lines[j].strip(" \t"):
            empty, j = empty + 1, j + 1
        if j >= len(lines):
            return None
        line = lines[j]
        if len(line) - len(line.lstrip(" ")) <= ind:
            return None
        out.append("\n" * empty if empty else "" if joined else " ")
        keep = len(out)
        i = len(line) - len(line.lstrip(" \t"))


def _yaml_key_col(line):
    """-> (column where the mapping's keys start, whether this line opens a list
    item). `-   id: X` has its keys at the column of `id`, and the keys that
    follow it sit at that column with no dash. A dash before a plain scalar
    (`- levonordefrin`) is not a key line; its indentation is what it looks like."""
    m = RE_YAML_ITEM_KEY.match(line)
    if m:
        return len(m.group(1)) + 1 + len(m.group(2)), True
    return len(line) - len(line.lstrip()), False


def _yaml_continues(lines, j, ind, depths):
    """Is the next line that holds anything, other than a comment, indented past
    the key column `ind`? Then the value of the key at lines[j] goes on there."""
    for k in range(j + 1, len(lines)):
        line = lines[k]
        text = line.strip()
        if text and not text.startswith("#"):
            if depths is not None and text.startswith(("}", "]")) and depths[k][1] < depths[j][0]:
                return False  # an indented closer ends this key's mapping
            return len(line) - len(line.lstrip(" ")) > ind
    return False


# Skip plain text in one jump. In flow style even brackets embedded in
# plain text are structural. Apostrophes are not.
_YAML_FLOW_TOKEN = re.compile(r"[][{},]|:(?=\s|$)|(?<!\S)#")
# An anchor or a tag in front of a value; the value itself comes after it.
_YAML_PROPERTY = re.compile(r"(?:!<[^>\s]*>|![^\s,\[\]{}]*|&[^\s,\[\]{}]+)(?=[\s,\]}]|$)")
_YAML_BLOCK_TOKEN = re.compile(r":(?=\s|$)|(?<!\S)#")


def _yaml_depths(lines, yaml_file, rel):
    """Index entry, minimum and exit depth, plus lines starting inside text."""
    def warn(text):
        # Most prose holds no record: a warning there would bury the ones that count.
        if any(RE_YAML_ID.match(line) for line in lines):
            print(f"{rel}: {text}", file=sys.stderr)

    def fallback(reason):
        warn(f"{reason}, using legacy YAML sibling search")
        return None

    rows = []
    doc_start = 0
    depth = 0
    quote = block = plain = None
    owner = None        # column of a key or dash whose value starts on a later line
    for line in lines:
        content = line.lstrip(" ")
        indent = len(line) - len(content)
        if content.startswith("\t"):
            return fallback("tab in indentation")
        if RE_YAML_DOC.match(line if yaml_file else content):
            if quote:
                return fallback("unclosed quote")
            if depth:
                # Searches never cross a marker. Retry just the unfinished
                # document so a literal bracket in the next one stays text.
                warn("unclosed flow collection at document marker, "
                     "using legacy YAML sibling search for preceding document")
                rows[doc_start:] = [(0, 0, 0, True)] * (len(rows) - doc_start)
            doc_start = len(rows)
            depth = 0
            block = plain = owner = None
            if not content[3:].strip() or content[3:].lstrip().startswith("#"):
                rows.append((0, 0, 0, False))
                continue
        if block is not None:
            if not content or indent > block:
                rows.append((depth, depth, depth, True))
                continue
            block = None

        start = low = depth
        continued = bool(quote)
        i = indent
        # A plain scalar can wrap across blank lines. In block style it
        # must stay deeper than its key or dash. Flow delimiters, not
        # indentation, separate flow values. Comments end either kind.
        if not content:
            rows.append((start, low, depth, continued))
            continue
        value = plain is None or (not depth and indent <= plain)
        base = indent if value else plain
        if value and owner is not None and indent > owner:
            base = owner    # it wraps below its key, not below its own first line
        plain = None
        while i < len(line):
            if quote:
                ch = line[i]
                i += 1
                if quote == '"' and ch == '\\':
                    i += 1
                elif ch == quote:
                    if quote == "'" and line.startswith("'", i):
                        i += 1
                    else:
                        quote = None
                        value = False
                        if depth and line.startswith(":", i):
                            i += 1  # JSON-style quoted key without a space
                            value = True
                continue
            ch = line[i]
            if ch.isspace():
                i += 1
                continue
            if ch == "#" and (not i or line[i-1].isspace()):
                break
            if value and _YAML_PROPERTY.match(line, i):
                i = _YAML_PROPERTY.match(line, i).end()
                continue
            if value and ch in "'\"":
                quote = ch
            elif value and ch == "-" and (i + 1 == len(line) or line[i+1].isspace()):
                base = i  # a plain list item wraps below the dash
            elif value and not depth and ch in "|>" and _YAML_BLOCK.fullmatch(line[i:].rstrip()):
                block = base        # the sign can stand alone, below its key
                break
            elif (value or depth) and ch in "[{":
                depth += 1
                value = True
            elif ch in "]}" and (depth or value or i > indent):
                if not depth:
                    return fallback("unexpected flow closer")
                depth -= 1
                low = min(low, depth)
                value = False
            else:
                token = (_YAML_FLOW_TOKEN if depth else _YAML_BLOCK_TOKEN).search(line, i)
                if not token:
                    plain = base
                    break
                if token[0] == "#":
                    break
                if not depth and token[0] == ":":
                    # In "- key: text" the next key is deeper than the dash.
                    base = _yaml_key_col(line)[0] if content.startswith("-") else indent
                value = token[0] in ":,"
                i = token.start() + int(value)
                continue
            i += 1
        if not content.startswith("#"):
            said = re.sub(r"\s#.*$", "", line).rstrip()
            words = said.split()
            if words and all(map(_YAML_PROPERTY.fullmatch, words)):
                rows.append((start, low, depth, continued))
                continue                    # the owner still waits for its value
            while words and _YAML_PROPERTY.fullmatch(words[-1]):
                said = said[:said.rindex(words.pop())].rstrip()
            owner = None
            if not depth and said.endswith(":"):
                owner = _yaml_key_col(line)[0]
            elif not depth and said.endswith("-") and not said.strip("- "):
                owner = len(said) - 1       # "-", or the last of "- -"
        rows.append((start, low, depth, continued))
    if quote:
        return fallback("unclosed quote")
    if depth:
        return fallback("unclosed flow collection")
    return rows


_YAML_LEAD = re.compile(r"(\s*)((?:-(?:\s+|$))*)")
_YAML_KEYED = re.compile(r"""(?:"[^"]*"|'[^']*'|[^\s"'#\[\]{}&*!|>%@`,-](?:[^#]|(?<=\S)#)*?):(?:\s+(?P<val>.*)|\s*)$""")
# A finished identifier at the end of a line: `[ID]` and at most closing punctuation
# or a `|` between two terms.
# The line after it begins something new, in carried text of any kind.
_ENDS_ID = re.compile(r"\[[A-Za-z][A-Za-z0-9]*:[A-Za-z0-9][A-Za-z0-9.\-]*\][.,;:|)\s]*\Z")


def _yaml_carried(lines, depths, yaml_file):
    """For each line, does it carry on a scalar begun earlier? A plain value that
    goes on below its key or dash (deeper than the key), the lines of a block
    scalar after its first, and the lines inside a quoted value. The first line
    of a value, below an empty key or a block header, is a start. -> [bool]."""
    out = []
    owner = block = None     # column a deeper line must pass to carry a plain value on
    seen_block = False
    prev = ""                # the last line with text in this scalar
    for k, line in enumerate(lines):
        text = line.strip()
        indent = len(line) - len(line.lstrip(" "))
        if RE_YAML_DOC.match(line if yaml_file else line.lstrip()):
            owner = block = None
            out.append(False)
            continue
        if block is not None:
            if not text or indent > block:
                out.append(bool(text) and seen_block and not _ENDS_ID.search(prev))
                seen_block = seen_block or bool(text)
                prev = text or prev
                continue
            block = None
        if not text:
            out.append(False)
            continue
        if text.startswith("#"):
            owner = None            # a comment line ends a plain value
            out.append(False)
            continue
        if depths is not None and depths[k][0] > 0:
            owner = None            # inside a flow collection: commas separate values
            out.append(False)
            continue
        if depths is not None and depths[k][3]:
            out.append(not _ENDS_ID.search(prev))   # inside a quoted value begun above
            owner, prev = None, text
            continue
        if owner is not None and indent > owner:
            out.append(not _ENDS_ID.search(prev))
            prev = text
            continue
        out.append(False)
        owner = None
        said = re.split(r"(?<!\S)#", line, maxsplit=1)[0].rstrip()
        prev = said
        lead = _YAML_LEAD.match(said)
        rest = said[lead.end():]
        col = lead.end()
        dash = indent + lead.group(2).rstrip().rfind("-") if lead.group(2) else None
        if not rest:
            continue
        key = _YAML_KEYED.match(rest)
        # A key or a dash owns what is deeper than it. A bare plain line owns nothing:
        # the line after it, at its own indentation, goes on with the same scalar.
        value, anchor = (rest, dash if dash is not None else indent - 1) if not key else (
            (key.group("val") or "").strip(), col)
        if not value:
            continue
        if _YAML_BLOCK.fullmatch(value):
            block, seen_block = anchor, False
        elif value[0] not in "\"'[{&!*":
            owner = anchor
    return out


def _blank_quoted(text):
    """`text` with each quoted part that closes written as `""`. A quote that starts
    a word opens one. Read once: a kind that is not closed is not tried again."""
    out, last, dead = [], 0, set()
    for m in re.finditer(r"""(?<!\w)["']""", text):
        at, quote = m.start(), m.group()
        if at < last or quote in dead:
            continue
        hit = (_BQ_DOUBLE if quote == '"' else _BQ_SINGLE).match(text, at)
        if not hit:
            dead.add(quote)      # nothing closes it, so nothing closes a later one of its kind
            continue
        out += [text[last:at], '""']
        last = hit.end()
    return "".join(out) + text[last:]


_BQ_DOUBLE = re.compile(r'"(?:[^"\\]|\\.)*"')
_BQ_SINGLE = re.compile(r"'(?:[^']|'')*'")


def _yaml_candidates(lines, idx, ind, direction, yaml_file, depths):
    """Walk within the id's mapping. A closer can share a line with a key,
    so going forward test the previous line before crossing to the next."""
    if depths is not None:
        level = depths[idx][0]
    else:
        nested = 0
    end = len(lines) if direction == 1 else -1
    for j in range(idx + direction, end, direction):
        cand = lines[j]
        if RE_YAML_DOC.match(cand if yaml_file else cand.lstrip()):
            break
        if depths is not None:
            start, low, _, continued = depths[j]
            if direction == 1:
                if depths[j-1][1] < level or start < level:
                    break
            elif low < level:
                break
            if start > level or continued:
                continue
        content = cand.lstrip()
        if not content or content.startswith("#"):
            continue
        if len(cand) - len(content) > ind:
            continue
        if cand.startswith("- ", ind) and not cand[:ind].strip():
            continue  # indentless sequence under a peer key
        if depths is not None:
            if content.startswith(("{", "[")):
                break
        else:
            # Legacy fallback for files the depth pass could not follow.
            # The line without quoted text and comment: only real brackets are left.
            body = _blank_quoted(cand.lstrip())
            body = re.sub(r"(?<!\s)\s+#.*$", "", body).rstrip()
            if body.startswith(("}", "]")):
                # A `]` or `}` at the key's column ends a VALUE when its opener
                # is a peer line: seen already going down, still above going up.
                if "{" in body or "[" in body:
                    break                   # one collection closes, the next opens
                if direction == 1:
                    if not nested:
                        break               # our own mapping closes
                    nested -= 1
                else:
                    nested += 1
                continue
            if body.startswith(("{", "[")):
                break                       # another flow collection
            if sum(map(body.count, "{[")) > sum(map(body.count, "}]")):
                nested += direction         # this line opens such a value
        yield j


def _yaml_sibling(lines, idx, rx, yaml_file, depths):
    """The value of the key `rx` reads, in the SAME mapping as the `id:` at
    lines[idx]: at the same key column, within 3 lines, after it first and then
    before it. Count only peer lines, skipping comments, blanks and deeper
    values, and the closing line of a value written over several lines. Stop
    at another id, list item, flow collection or shallower column. An id opening
    a list item cannot have a sibling above it. Stop at a document
    marker: in a YAML file only one at the start of the line, elsewhere at any
    indentation, because a YAML block quoted in .rst or Markdown is indented.
    -> the value, None if there is none, or an Unread."""
    ind, opens = _yaml_key_col(lines[idx])
    if depths is not None and depths[idx][3]:
        # Prose and literal examples can contain complete YAML records.
        depths = None
    for direction in ((1,) if opens else (1, -1)):
        remaining = 3
        for j in _yaml_candidates(lines, idx, ind, direction, yaml_file, depths):
            cand = lines[j]
            remaining -= 1
            c_ind, c_opens = _yaml_key_col(cand)
            if c_ind != ind or RE_YAML_ID.match(cand):
                break
            if c_opens and direction == 1:
                break                       # the next list item: another mapping
            m = rx.match(cand)
            if m:
                v = m.group(1)
                if v.startswith('"') and not _YAML_DQ_CLOSES.match(v):
                    whole = _yaml_dq_lines(lines, j, m.start(1), ind)
                    if whole is None:
                        return Unread(v)    # never judge the part that was read
                    v = whole
                elif v.startswith('"') and not _YAML_DQ.fullmatch(v):
                    return Unread(v)        # more text after the closing quote
                elif v.startswith("'") and not _YAML_SQ.fullmatch(v):
                    return Unread(v)        # not closed here, or more text after it
                elif _YAML_BLOCK.fullmatch(v):
                    return Unread(v)        # a block value: not read
                elif not v.startswith(('"', "'")) and _yaml_continues(lines, j, ind, depths):
                    return Unread(v)        # a plain value that goes on, or starts, below
                else:
                    v = _yaml_scalar(v)
                v = v.strip()
                if v:
                    return v
            if c_opens or not remaining:
                break
    return None
# `label` shaped like a Biolink category: one CamelCase word ("Drug", "BiologicalProcess").
RE_CATEGORY = re.compile(r"[A-Z][a-z0-9]*(?:[A-Z][a-z0-9]*)*")

_ID_TOKEN_RE = re.compile(r'"' + _PAD + '(' + CURIE_RE + r')' + _PAD + '"')


def _invisible_mark(ch):
    """A mark that only picks a glyph and is no part of a name: the variation
    selectors (an emoji or a CJK form), the combining grapheme joiner and the
    Mongolian free variation selectors. They are marks (Mn), but not the kind a
    vowel sign is."""
    o = ord(ch)
    return (0xFE00 <= o <= 0xFE0F or 0xE0100 <= o <= 0xE01EF
            or o == 0x034F or 0x180B <= o <= 0x180D)


def _letter(ch):
    """A letter or digit of any script, or a mark that belongs to one: a vowel
    sign in Hindi or Thai is a mark, and without it two words can look the same.
    A mark that only selects a glyph is not (`_invisible_mark`)."""
    return (ch.isalnum() or unicodedata.category(ch) in ("Mn", "Mc")) and not _invisible_mark(ch)


def norm(s):
    """What two labels are compared by: NFKC, case folded, and only the letters
    and digits of any script kept, so space, punctuation and case do not count.
    (Only a-z and 0-9 were kept once, and two labels in Cyrillic or Chinese were
    the same label.) A label with no letter or digit left is compared stripped."""
    # The trade mark and service mark signs are dropped BEFORE NFKC, which would
    # turn them into the letters TM and SM: `Seizure™` is the name `Seizure`.
    # (A raised digit stays a digit: `cm²` and `cm³` are different names.)
    folded = unicodedata.normalize("NFKC", (s or "").replace("\u2122", "").replace("\u2120", "")).casefold()
    return "".join(ch for ch in folded if _letter(ch)) or folded.strip()


COMPONENT_EXTS = (".html", ".vue", ".svelte")
SKIPPED_FILES = []
FILES_NOT_READ = []
FILES_NOT_READ_WHY = {}   # path -> why, for the entries of FILES_NOT_READ that have a reason
FILES_NOT_UTF8 = []       # read anyway, with replacement characters, and holding an identifier-shaped token


def _not_read(rel, why=None):
    """A file this run did not read, so it can never end clean."""
    if rel not in FILES_NOT_READ:
        FILES_NOT_READ.append(rel)
    if why:
        FILES_NOT_READ_WHY[rel] = "%s; %s" % (FILES_NOT_READ_WHY[rel], why) if rel in FILES_NOT_READ_WHY else why


# An identifier-shaped token: a known prefix (any case) and a local part with a
# digit, written with a colon or an underscore; or a colon form with a capital
# in its prefix (OMIM:123, MeSH:D003920). `localhost:8080` and `my_var_1` are not.
_ID_SHAPE = re.compile(r"(?<![A-Za-z0-9])([A-Za-z][A-Za-z0-9]*)([:_])[A-Za-z0-9]*[0-9][A-Za-z0-9.\-]*")


def _id_shaped(text):
    for m in _ID_SHAPE.finditer(text):
        if m.group(1).upper() in PREFIX_ONTOLOGY or (m.group(2) == ":" and m.group(1) != m.group(1).lower()):
            return True
    return False


_BOMS = ((codecs.BOM_UTF32_LE, "utf-32"), (codecs.BOM_UTF32_BE, "utf-32"),
         (codecs.BOM_UTF16_LE, "utf-16"), (codecs.BOM_UTF16_BE, "utf-16"))


def _is_regular(path):
    """False for a pipe, a socket or a device, whatever the path is called. Opening
    one can wait for ever, so it is never opened. A link is followed; a file that
    cannot be examined is left to the open, which names it."""
    hook = os.environ.get("OTV_TEST_NOT_REGULAR")
    if hook and os.path.basename(path).startswith(hook):
        return False        # test hook only: pretend this file is a named pipe
    try:
        return stat.S_ISREG(os.stat(path).st_mode)
    except OSError:
        return True


def _decode(data):
    """-> (text, valid_utf8). A byte order mark for UTF-16 or UTF-32 decodes the
    file as that. Any other file with a NUL byte is not text this tool can read,
    and neither is a file whose mark does not decode: ValueError. Bad UTF-8 is
    read with replacement characters, as it always was."""
    for bom, encoding in _BOMS:
        if data.startswith(bom):
            try:
                return data.decode(encoding), True
            except UnicodeError:
                raise ValueError("the %s mark does not decode" % encoding.upper())
    if b"\0" in data:
        raise ValueError("NUL byte, no UTF-16 or UTF-32 mark")
    try:
        return data.decode("utf-8-sig"), True
    except UnicodeDecodeError:
        return data.decode("utf-8-sig", errors="replace"), False
SKIPPED_DIRS = []      # (path relative to its scan root, count of files of a type we read)
LINKED_DIRS = []       # the same, for a link to a folder: never followed (a link can loop), but named
LABEL_DEFERRED = [0]   # times a category-shaped `label` gave way to the `name` beside it


def _explicit_norm(value):
    # ASCII-only normalization would make Véxi and Vöxi identical.
    value = unicodedata.normalize("NFC", value or "").casefold()
    return "".join(ch for ch in value if _letter(ch)) or value.strip()


def _is_yaml(name):
    return name.lower().endswith(YAML_EXTS)


def _is_read(name):
    return name.lower().endswith(FILE_EXTS) or _is_yaml(name)


def _skip_component(base, path):
    if not path.lower().endswith(COMPONENT_EXTS):
        return False
    SKIPPED_FILES.append(os.path.relpath(path, base))
    return True


def _count_readable(top, base, listing=True):
    n = 0
    for _dp, _dn, fns in os.walk(top):      # no followlinks: a link inside is not entered
        for f in sorted(fns):
            if _is_read(f):
                n += 1
            elif listing and f.lower().endswith(COMPONENT_EXTS):
                _skip_component(base, os.path.join(_dp, f))
    return n


def iter_files(roots):
    seen = []
    for index, root in enumerate(roots, 1):
        if not os.path.isdir(root):      # a file, or a pipe, socket or device (never opened)
            base = os.path.dirname(os.path.abspath(root))
            if not _skip_component(base, root):
                seen.append((index, os.path.basename(root), root))
            continue
        base = os.path.abspath(root)
        closed = []
        for dirpath, dirnames, filenames in os.walk(base, onerror=lambda e: closed.append(e.filename)):
            # A skipped directory is not read, but it is COUNTED, so the summary
            # can say when it holds files of a type this tool reads (a project
            # may publish its data under build/).
            for d in sorted(d for d in dirnames if d in SKIP_DIRS):
                n = _count_readable(os.path.join(dirpath, d), base)
                if n:
                    SKIPPED_DIRS.append((os.path.relpath(os.path.join(dirpath, d), base), n))
            # A link to a folder is not followed either (it can lead back to
            # where it stands), and it is counted and named in the same way, whether
            # it leads out of this scan root or into it.
            for d in sorted(d for d in dirnames if d not in SKIP_DIRS and os.path.islink(os.path.join(dirpath, d))):
                n = _count_readable(os.path.join(dirpath, d), base, listing=False)
                if n:
                    LINKED_DIRS.append((os.path.relpath(os.path.join(dirpath, d), base), n))
            dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
            for fn in sorted(filenames):
                if not _skip_component(base, os.path.join(dirpath, fn)) and _is_read(fn):
                    path = os.path.join(dirpath, fn)
                    seen.append((index, os.path.relpath(path, base), path))
        for path in closed:     # a folder that cannot be listed
            rel = os.path.basename(base) if path == base else os.path.relpath(path, base)
            FILES_NOT_READ.append(rel + "/")
    # A relative path is the file identity used for pair deduplication and
    # table diagnostics. Disambiguate collisions without leaking host paths.
    if len(roots) > 1 and len({rel for _, rel, _ in seen}) < len(seen):
        return [(f"root-{index}/{rel}", path) for index, rel, path in seen]
    return [(rel, path) for _, rel, path in seen]


def extract_json(text, rel, out):
    """Keep object boundaries and source order, including duplicate keys."""
    class Object(list):
        pass

    # json.loads decides what each string means. Consume its source span in
    # the same order, so repeated (even escaped) ids get their own positions.
    strings = iter(_RS_PLAIN.finditer(text))
    code = _Code(text, rel, out)

    # The decoder and the source walk can hit different recursion limits.
    # Publish no verdicts or counts until both have finished.
    objects = []

    def walk(value, depth=0):
        if depth >= 1000:
            raise RecursionError
        if isinstance(value, str):
            m = next(strings)
            return code.literal(m.start(), m.end(), value)
        if isinstance(value, Object):
            # Visit every spelling for accounting, but use the final
            # value of each key for pairing, like json.loads.
            fields = {}
            for key, item in value:
                walk(key)
                fields[key] = walk(item, depth + 1)
            objects.append(fields)
        elif isinstance(value, list):
            for item in value:
                walk(item, depth + 1)
        return None, None

    try:
        walk(json.loads(text, object_pairs_hook=Object))
    except (ValueError, RecursionError) as error:
        reason = "nesting too deep" if isinstance(error, RecursionError) else "cannot parse JSON"
        RS_LEX_WARN.append(f"{rel}:{getattr(error, 'lineno', 1)}: {reason}, using line patterns")
        return False
    for fields in objects:
        code.fields(fields.items())
    code.account()
    return True


# ── Rust ─────────────────────────────────────────────────────────────────────
# Rust source writes terms in shapes none of the extractors above can see, and
# the live phenopacket tooling is Rust. Two extractors, both deliberately narrow.
#
# The identifier here must be COLON form. The underscore form the other
# extractors accept (HP_0001250) would turn every transcript accession in Rust
# source -- "NM_000138.5" -- into a pair with an unknown prefix.
RS_CURIE_RE = r"[A-Za-z][A-Za-z0-9]*:[A-Za-z0-9][A-Za-z0-9\.\-]*"
# ── Rust string lexer ───────────────────────────────────────────────────────
# Finds the string literals in Rust source the way the compiler does, so a quote
# the old per-line pattern did not model can no longer knock the reader out of
# step. Knows: plain "..." (escapes, multi-line, `\`-continued), raw r"..",
# r#".."#, r##".."## (no escapes), char literals ('"', '\'', '\n', '\u{..}')
# against lifetimes ('a), and line / nested block comments. Byte (b".."), raw
# byte (br".."), and C (c"..", cr"..") strings are SKIPPED, not misread: they
# are bytes, not text, and never become a token. Their SPANS are still recorded,
# with every other literal's, so an identifier inside one is counted (see the
# accounting pass at the end of extract_rust).
#
# Code inside comments is still read, as the other extractors do. Each block,
# run of comment-only lines or trailing comment has its own context.
# A comment between two arguments is blank space to the surrounding code.
# LIMITS, in commented-out structs over several lines: the pair is not read, and
# the id is counted as NOT checked, when the lines are commented twice (`// //`,
# or `//` inside `///`), or when prose with a lone brace stands between the id
# and its label.
#
# FAIL-LOUD ON LOST SYNC. A quote with no closing quote used to cost one line.
# A lexer that guesses wrong can cost the rest of the file, so an unterminated
# string or block comment is counted in RS_LEX_WARN and printed in the header;
# the stray quote is then skipped and reading resumes after it.
RS_LEX_WARN = []          # "rel:line: what" -- one per place the lexer lost sync
_RS_IDENT = re.compile(r"\w+")   # unicode-aware, to agree with str.isalnum below
# An identifier wherever it sits in text, found by its PREFIX: letters, then a
# colon, then something that can start a local part. A letter or digit before the
# prefix means it is the tail of a longer word (`9HP:1`, `XHP:1`); an underscore
# does not (`term_HP:1`). Nothing is required AFTER the identifier: `HP:1_label`
# is `HP:1` followed by other text, and a lookahead there once made it vanish.
_RS_PREFIX_AT = re.compile(r"(?<![A-Za-z0-9])([A-Za-z][A-Za-z0-9]*):(?=[A-Za-z0-9])")
_RS_LOCAL = re.compile(r"[A-Za-z0-9][A-Za-z0-9\.\-]*")
# The underscore spelling (HP_0001250, and the tail of an OBO PURL). The pairing
# readers refuse it in Rust, because NM_000138.5 is a transcript and not a term,
# so it can never be judged here. It is still an identifier somebody wrote, so it
# is COUNTED, and only when the prefix is spelled exactly as a known ontology's.
# Nothing is required after it: `HP_0001250_label` is counted, as
# `HP:0001250_label` is.
_RS_UNDERSCORE = re.compile(r"(?<![A-Za-z0-9])([A-Za-z]+)_(\d[A-Za-z0-9]*)")
_RS_EXACT_PREFIX = None     # filled on first use: PREFIX_ONTOLOGY keys in their written spelling
_RS_PLAIN = re.compile(r'"[^"\\]*(?:\\.[^"\\]*)*"', re.S)
_RS_COLON = re.compile(r"[ \t\r\n]*:[ \t\r\n]*")
_RS_WS_LINE = re.compile(r"[ \t]*")
_RS_WS = re.compile(r"[ \t\r\n]*")
_RS_LABEL_KEYS = frozenset(("label", "name", "term", "title", "text", "description", "rdfs:label", "preferredlabel"))
_RS_RAWOPEN = re.compile(r'(#*)"')
_RS_STR_PREFIX_BYTES = ("b", "br", "c", "cr")


def _rs_lex(text, rel="?"):
    """-> (tokens, comment_spans). A token is (start, end, value, ctx, raw): ctx
    0 is code, any other number names the comment the string sits in."""
    toks, spans, kspans, ctx_counter = [], [], [], [0]
    lits = []          # (start, end) of EVERY string literal, any kind: plain, raw, byte, C
    n = len(text)

    lost = []          # offsets where the lexer lost sync (an unclosed string or comment)

    def warn(pos, what):
        lost.append(pos)
        RS_LEX_WARN.append("%s:%d: %s" % (rel, text.count("\n", 0, pos) + 1, what))

    known = {}          # opener -> (offset just past it, True), or (the end searched, False)

    def block_end(i, end):
        """Offset just past the (nested) block comment opening at i, or end."""
        at, closed = known.get(i, (0, None))
        if closed and at <= end:
            return at, True
        if closed is False and at >= end:
            return end, False
        opened, k = [], i
        while k < end:
            if text.startswith("/*", k):
                opened.append(k); k += 2
            elif text.startswith("*/", k):
                k += 2
                known[opened.pop()] = (k, True)
                if not opened:
                    return k, True
            else:
                k += 1
        for p in opened:
            known[p] = (end, False)
        return end, False

    def scan(i, end, mode, ctx):
        dead_end = None
        while i < end:
            ch = text[i]
            if mode == "code" and text.startswith("//", i):
                start = text.rfind("\n", 0, i) + 1
                standalone = not text[start:i].strip()
                ctx_counter[0] += 1
                c = ctx_counter[0]
                # Scan quotes one line at a time, but share the pairing context.
                while True:
                    j = text.find("\n", i, end)
                    j = end if j < 0 else j
                    body = i + 2
                    if body < j and text[body] in "/!":
                        body += 1
                    scan(body, j, "line", c)
                    if not standalone or j == end:
                        break
                    i = _RS_WS_LINE.match(text, j + 1, end).end()
                    if not text.startswith("//", i):
                        break
                spans.append((start if standalone else i, j))
                i = j
                continue
            if mode == "line" and text.startswith("//", i):
                # A diagnostic or disabled field behind commented-out code.
                ctx_counter[0] += 1
                scan(i + 2, end, "tail", ctx_counter[0])
                return
            if text.startswith("/*", i):
                j, closed = block_end(i, end)
                if not closed and mode in ("code", "block"):
                    warn(i, "block comment never closes")
                ctx_counter[0] += 1
                c = ctx_counter[0]
                if mode == "code":
                    spans.append((i, j))
                scan(i + 2, j - 2 if closed else j, "block", c)
                i = j
                continue
            if ch == "'":
                # char literal or lifetime. '\x' -> closes at the next quote
                # after the escaped character; 'x' -> exactly one char.
                if i + 1 < end and text[i + 1] == "\\":
                    j = text.find("'", i + 3, min(end, i + 14))
                    if j >= 0 and "\n" not in text[i:j]:
                        i = j + 1
                        continue
                elif i + 2 < end and text[i + 1] != "\n" and text[i + 2] == "'":
                    lits.append((i, i + 3))
                    i += 3
                    continue
                i += 1          # a lifetime / label: only the quote itself
                continue
            if ch == '"' or ch == "_" or ch.isalnum():
                kind, k, body_at = "plain", i, None
                if ch != '"':
                    m = _RS_IDENT.match(text, i, end)
                    word = m.group(0)
                    k = m.end()
                    raw = word in ("r", "br", "cr")
                    if raw and k < end:
                        mo = _RS_RAWOPEN.match(text, k, end)
                        if mo:
                            kind, body_at = "raw", mo
                    if kind != "raw":
                        if word in _RS_STR_PREFIX_BYTES and k < end and text[k] == '"':
                            kind = "bytes"
                        else:
                            i = k       # an ordinary identifier or number
                            continue
                    pre = word
                else:
                    pre = ""
                if kind == "raw":
                    hashes = body_at.group(1)
                    close = '"' + hashes
                    j = text.find(close, body_at.end(), end)
                    if j < 0:
                        if mode == "code":
                            warn(i, "raw string never closes")
                        i = body_at.end()
                        continue
                    lits.append((i, j + len(close)))
                    if pre == "r":
                        toks.append((i, j + len(close), _unpad(text[body_at.end():j], RS_CURIE_RE), ctx, True))
                        # The quoted strings INSIDE a raw string (an embedded
                        # JSON fixture) are read as candidates too, each blob
                        # in a context of its own, so a wrong pair in it is
                        # reported even when the same identifier is paired
                        # correctly elsewhere. Found in review.
                        ctx_counter[0] += 1
                        rc, p, key = -ctx_counter[0], body_at.end(), None
                        while True:
                            p = text.find('"', p, j)
                            if p < 0:
                                break
                            mm = _RS_PLAIN.match(text, p, j)
                            if not mm:
                                # No closing quote from here to the end of the blob.
                                # Any later quote is reached by this same scan in the
                                # same state, so it fails the same way: stop, rather
                                # than retry from every quote (quadratic on pasted
                                # escaped JSON).
                                break
                            # Embedded quotes delimit candidates, but Rust
                            # continuations have no meaning inside a raw literal.
                            val = mm.group(0)[1:-1]
                            colon = _RS_COLON.match(text, mm.end(), j)
                            if colon:
                                # A JSON key is a name, not a label. It is blanked
                                # (with its colon) so `"id": X, "label": Y` reads as
                                # two adjacent literals, and remembered so the value
                                # can be judged by it. Looked at by index: slicing the
                                # rest of the blob per string made big blobs quadratic.
                                kspans.append((p, colon.end()))
                                key = (val.lower(), colon.end())
                                p = colon.end()
                                continue
                            # Under a key, a string is a candidate only if it is an
                            # identifier or the key says it is a label; `"note": "x"`
                            # next to an id is not a pair.
                            if (key is not None and key[1] <= p
                                    and _RS_WS.fullmatch(text, key[1], p)
                                    and key[0] not in _RS_LABEL_KEYS
                                    and not key[0].endswith("label")
                                    and re.fullmatch(RS_CURIE_RE, _trim(val)) is None):
                                key = None
                                p = mm.end()
                                continue
                            key = None
                            toks.append((p, mm.end(), _unpad(val, RS_CURIE_RE), rc, False))
                            p = mm.end()
                    i = j + len(close)
                    continue
                q = k if ch != '"' else i      # offset of the opening quote
                m = None if end == dead_end else _RS_PLAIN.match(text, q, end)
                if not m:
                    dead_end = end      # nothing closes this one, so nothing closes a later one before `end`
                    if mode == "code":      # prose in a comment may hold a lone quote
                        warn(q, "string never closes")
                    i = q + 1
                    continue
                lits.append((i, m.end()))
                if kind == "plain":
                    toks.append((i, m.end(), _unpad(_rs_unescape(m.group(0)[1:-1]), RS_CURIE_RE), ctx, False))
                i = m.end()
                continue
            i += 1

    scan(0, n, "code", 0)
    return toks, spans, kspans, lits, (min(lost) if lost else None)


_RS_WRAP = r'(?:&\s*)?(?:(?:Some|String::from)\s*\(\s*)?'
_RS_TAIL = r'(?:\s*\.\s*(?:to_string|to_owned|into)\(\s*\))?(?:\s*\))?'
# What may sit between two literals for them to count as ADJACENT ARGUMENTS:
# a conversion, .parse().unwrap() or ).as_str(), an optional closing paren of Some(..), one comma,
# an optional Some( / String::from( / & opener. Nothing else -- not a field
# name, not `).expect(`, not the `), (` between two tuples. That last one is
# what stops a label being borrowed from the neighbouring tuple.
_RS_PARSE = r'\s*\.\s*parse\(\s*\)\s*\.\s*unwrap\(\s*\)'
_RS_AS_STR = r'\s*\)\s*\.\s*as_str\(\s*\)'
RE_RS_BETWEEN = re.compile('(?:' + '|'.join((_RS_TAIL, _RS_PARSE, _RS_AS_STR)) + ')'
                           + r'\s*,\s*' + _RS_WRAP + r'\Z')
RE_RS_FIELD_ID = re.compile(
    r'(?<![A-Za-z0-9_])([A-Za-z0-9_]*?)_?id\s*:\s*' + _RS_WRAP + r'"' + _PAD + '(' + RS_CURIE_RE + r')' + _PAD + '"')

def _rs_label_ok(s):
    s = s.strip()
    return (0 < len(s) <= 200 and re.search(r"[A-Za-z]", s) is not None
            and not re.fullmatch(RS_CURIE_RE, s) and s not in ("label", "id", "type"))


def _rs_inline_span(line, pos):
    """(open, close) of the innermost { .. } around `pos` that both opens and
    closes on this line, or None. Literal contents have been masked."""
    depth, start = 0, None
    for i in range(pos, -1, -1):
        ch = line[i]
        if ch == "}":
            depth += 1
        elif ch == "{":
            if depth == 0:
                start = i
                break
            depth -= 1
    if start is None:
        return None
    depth = 0
    for j in range(pos, len(line)):
        ch = line[j]
        if ch == "{":
            depth += 1
        elif ch == "}":
            if depth == 0:
                return (start, j)
            depth -= 1
    return None


def _rs_blank_inline(s, shape):
    """`s` with every balanced { .. } on the line replaced by spaces."""
    out, stack = list(s), []
    for i, ch in enumerate(shape):
        if ch == "{":
            stack.append(i)
        elif ch == "}" and stack:
            a = stack.pop()
            if not stack:
                for k in range(a, i + 1):
                    out[k] = " "
    return "".join(out)


# Rust identifiers with a resolvable prefix: every one seen, and every one that
# was paired with a label somewhere in the scan. The difference is printed as
# NOT checked, so a clean verdict is never read as "every identifier was looked
# at". Sets, across the whole scan -- a per-file sum counted the same
# identifier once per file and still called the total "distinct".
def _ids_in(text, a_, b_, exact, broad=False):
    """Every identifier with a known prefix written in text[a_:b_].
    -> [(offset, text as written, identifier)]; `written` is None for the
    underscore spelling. exact=True wants the prefix spelled as the ontology
    spells it; False takes any case, which is right inside a string."""
    global _RS_EXACT_PREFIX
    if _RS_EXACT_PREFIX is None:
        _RS_EXACT_PREFIX = set(PREFIX_ONTOLOGY) | set(CURIE_PREFIX_ALIAS.values())
    heads = [m for m in _RS_PREFIX_AT.finditer(text, a_, b_)
             if (m.group(1) in _RS_EXACT_PREFIX if exact else m.group(1).upper() in PREFIX_ONTOLOGY)
             or (broad and (not m.group(1).islower() or m.group(1) in MAP_PREFIXES
                            or any(c.isdigit() for c in _RS_LOCAL.match(text, m.end(), b_)[0])))]
    found = []
    for n_, m in enumerate(heads):
        end = _RS_LOCAL.match(text, m.end(), b_).end()
        # `HP:1-HP:2` and `HP:1.HP:2`: the local part of the first must not
        # swallow the prefix of the second, or the second is never seen.
        if n_ + 1 < len(heads) and heads[n_ + 1].start() < end:
            end = heads[n_ + 1].start()
        written = text[m.start():end]
        found.append((m.start(), written, written.rstrip(".-")))
    for m in _RS_UNDERSCORE.finditer(text, a_, b_):
        if m.group(1) in _RS_EXACT_PREFIX:
            found.append((m.start(1), None, "%s:%s" % (m.group(1), m.group(2))))
    return found


RS_IDS = {"occurrences": 0, "paired": 0, "unchecked": 0}
RS_OCC = set()      # (file, offset, 0, identifier): one per occurrence NOT paired


_RS_ESC = re.compile(r'\\(?:\r?\n[ \t\r\n]*|(["\\\']))')


def _rs_unescape(s):
    """Backslash-quote, backslash-backslash and backslash-apostrophe lose their
    backslash; a backslash at the end of a line also drops the newline and the
    next line's indentation, as the compiler does. Nothing else is touched."""
    return _RS_ESC.sub(lambda m: m.group(1) or "", s)


def extract_rust(text, rel, out):
    """Two shapes, measured on real Rust phenopacket tooling rather than guessed.

    1. Adjacent string-literal arguments, in EITHER order:
           HpoTermData::from_str("HP:0000574", "Thick eyebrow", "excluded")
           HpoTermDuplet::new("Delayed ability to sit", "HP:0025336")
           ("HP:0000006", "Autosomal dominant inheritance"),
           #[case("Y-linked inheritance", "HP:0001450")]
       The literal AFTER the identifier is preferred, matching every other
       extractor here. When there are plausible labels on both sides the order
       is genuinely ambiguous, so the pair passes if EITHER is the term's label
       and is reported against the following one otherwise.
    2. Struct fields sharing a stem: `hpo_id:` with `hpo_label:`, `disease_id:`
       with `disease_label:`, bare `id:` with `label:` -- on the same line, or
       within three lines at the same indentation.
    """
    first_new = len(out)
    paired_off = set()      # offsets of identifier tokens that made a pair
    starts = [0]
    for m in re.finditer(r"\n", text):
        starts.append(m.end())

    def lineno(off):
        lo, hi = 0, len(starts) - 1
        while lo < hi:
            mid = (lo + hi + 1) // 2
            if starts[mid] <= off:
                lo = mid
            else:
                hi = mid - 1
        return lo + 1

    toks, spans, kspans, lits, lost_at = _rs_lex(text, rel)
    # Gaps between code tokens are read from the text with comments blanked, so
    # `"HP:1", /* note */ "Seizure"` is two adjacent arguments. Inside one
    # comment only decoration is blanked, keeping offsets and commas intact.
    decorated = list(text)
    blank = list(text)
    for a, b in spans:
        prefix = r"(?m)^[ \t]*\*(?=[ \t])" if text.startswith("/*", a) else r"(?m)^[ \t]*//[/!]?"
        for mark in re.finditer(prefix, text[a:b]):
            decorated[a + mark.start():a + mark.end()] = " " * len(mark[0])
        for k in range(a, b):
            if not blank[k].isspace():
                blank[k] = " "
    decorated = "".join(decorated)
    blank = "".join(blank)
    # Inside a raw JSON blob only the KEYS (and their colons) are blanked, never
    # the surrounding comment: a blob in a commented-out line keeps its commas.
    keyblank = list(text)
    for a, b in kspans:
        for k in range(a, b):
            if keyblank[k] != "\n":
                keyblank[k] = " "
    keyblank = "".join(keyblank)

    # Keep offsets and line breaks, but only code delimiters have structure.
    shape = list(blank)
    comment_shape = list(decorated)
    for a, b in lits:
        for k in range(a, b):
            if text[k] in "{}[](),!=>":
                shape[k] = comment_shape[k] = " "
    comment_shape = "".join(comment_shape)
    shape = "".join(shape)
    # An assertion's direct arguments include diagnostic text, so their commas
    # separate, all but the first comma of assert_eq!, which sits between the
    # two values compared. Nested calls have their own commas. A map's arrows
    # pair only within one entry.
    boundaries, arrows = set(), set()
    macro_marks = re.compile(r"\b(assert_eq|assert|hashmap)\s*!\s*[(\[{]|=>|[][(){},]")

    def mark_commas(source, start, end):
        # Each comment context starts with an independent macro stack.
        stack = []
        for m in macro_marks.finditer(source, start, end):
            symbol = m[0][-1]
            if symbol in "([{":
                stack.append([m[1], 0])         # [macro or None, direct commas so far]
            elif stack and symbol in ")]}":
                stack.pop()
            elif stack and stack[-1][0]:
                macro = stack[-1]
                if symbol == ",":
                    macro[1] += 1
                    if macro != ["assert_eq", 1]:
                        boundaries.add(m.start())
                elif macro[0] == "hashmap":
                    arrows.add(m.start())

    mark_commas(shape, 0, len(shape))
    for a, b in spans:
        mark_commas(comment_shape, a, b)

    def adjacent(i, j):
        c = toks[i][3]
        src = decorated if c > 0 else (keyblank if c < 0 else blank)
        a, b = toks[i][1], toks[j][0]
        gap = src[a:b]
        if c >= 0:
            if gap.strip() == "=>":
                return src.find("=>", a, b) in arrows
            if src.find(",", a, b) in boundaries:
                return False
        return RE_RS_BETWEEN.match(gap) is not None

    # A CHAIN is a maximal run of adjacent literals: one argument list, one
    # tuple, one flat array. Order is decided per chain, never per file. Code
    # and each comment chain separately, so a string inside a comment never
    # sits between two arguments.
    chains, cur_by_ctx = [], {}
    for i in range(len(toks)):
        cur = cur_by_ctx.get(toks[i][3])
        if cur and not adjacent(cur[-1], i):
            chains.append(cur); cur = None
        if cur is None:
            cur = cur_by_ctx[toks[i][3]] = []
        cur.append(i)
    chains.extend(c for c in cur_by_ctx.values() if c)
    chains.sort(key=lambda c: c[0])

    for chain in chains:
        vals = [toks[i][2] for i in chain]
        is_id = [re.fullmatch(RS_CURIE_RE, v) is not None for v in vals]
        if not any(is_id):
            continue
        n = len(chain)
        alternating = n % 2 == 0 and all(is_id[k] != is_id[k + 1] for k in range(n - 1))
        if alternating:
            # A table. The first literal decides the order for ALL of it:
            #   ["HP:1", "Seizure", "HP:1", "Marfan syndrome"]   identifier first
            #   ["Seizure", "HP:1", "Marfan syndrome", "MONDO:2"] label first
            # Without this, the second identifier of the first table would find
            # "Seizure" on its other side and be excused -- a real mismatch
            # reported clean. Found in independent review before release.
            off = 0 if is_id[0] else 1
            for k in range(0, n, 2):
                idv, lab = vals[k + off], vals[k + 1 - off]
                if _rs_label_ok(lab):
                    out.append((idv, lab.strip(), rel, lineno(toks[chain[k + off]][0]), None))
                    paired_off.add(toks[chain[k + off]][0])
            continue
        # Not a table: each identifier takes the literal AFTER it. A literal
        # already taken that way is never offered again as someone's "other side".
        taken = set()
        for k in range(n):
            if is_id[k] and k + 1 < n and not is_id[k + 1] and _rs_label_ok(vals[k + 1]):
                taken.add(k + 1)
        for k in range(n):
            if not is_id[k]:
                continue
            nxt = vals[k + 1].strip() if (k + 1) in taken else None
            prv = (vals[k - 1].strip() if k > 0 and not is_id[k - 1] and (k - 1) not in taken
                   and _rs_label_ok(vals[k - 1]) else None)
            line_no = lineno(toks[chain[k]][0])
            if nxt is not None:
                # `prv` rides on THIS occurrence only. It used to be stored per
                # (identifier, label, file), which let one ambiguous call excuse
                # an unambiguous mismatch elsewhere in the same file.
                out.append((vals[k], nxt, rel, line_no, prv))
                paired_off.add(toks[chain[k]][0])
            elif prv is not None:
                out.append((vals[k], prv, rel, line_no, None))
                paired_off.add(toks[chain[k]][0])

    # Nested comments share the outer field text, but their literals have
    # distinct lexer contexts. Compare the positions of the opening quotes.
    literal_context = {t[0]: t[3] for t in toks}
    field_off = set()       # offset, in the text, of each identifier the struct-field reader paired
    # Field searches, including neighbouring lines, stay in one context.
    # Preserve commented examples without lending their fields to live code.
    # A leading block comment occupies columns but is not indentation.
    # Only \n ends a line, as in lineno(): splitlines() also splits at a form
    # feed or U+2028, and every later row would be compared with another one.
    def rows(source):
        return [row.rstrip("\r") for row in source.split("\n")]

    indents = [len(row) - len(row.lstrip()) for row in rows(text)]

    def field_lines():
        def context(source, structure, start):
            lines = rows(source)
            shapes = rows(structure)
            # A line can close one struct and open the next. Track the
            # enclosing opener across line breaks, even at equal indentation.
            offsets, owners, braces = [], [], [None]
            for j, row in enumerate(shapes):
                columns, scopes = [0], [braces[-1]]
                for mark in re.finditer(r"[{}]", row):
                    if mark[0] == "{":
                        braces.append((j, mark.start()))
                    elif len(braces) > 1:
                        braces.pop()
                    columns.append(mark.end())
                    scopes.append(braces[-1])
                owners.append((columns, scopes))

            def owner(j, column):
                positions, scopes = owners[j]
                return scopes[bisect.bisect_right(positions, column) - 1]

            for row in source.split("\n"):
                offsets.append(start)
                start += len(row) + 1
            for idx, line in enumerate(lines):
                if "id" in line:
                    yield lines, shapes, idx, offsets, owner

        yield from context(blank, shape, 0)
        for a, b in spans:
            if text.find("id", a, b) >= 0:
                comment = decorated[a:b]
                yield from context(comment, comment_shape[a:b], a)

    for lines, shapes, idx, offsets, owner in field_lines():
        line_at = offsets[idx]
        line = lines[idx]
        for m in RE_RS_FIELD_ID.finditer(line):
            stem, curie = m.group(1), m.group(2)
            pat = re.escape(stem) + (r'_?' if stem else r'')
            rx = re.compile(r'(?<![A-Za-z0-9_])' + pat + r'label\s*:\s*' + _RS_WRAP
                            + r'"((?:[^"\\]|\\.)*)"')
            rx_lead_id = re.compile(r'(?:pub\s+)?' + pat + r'id\s*:')

            original = lineno(line_at) - 1
            quote = m.start(2) - 1
            while line[quote] != '"':      # the opening quote: space may stand between it and the id
                quote -= 1
            id_context = literal_context.get(line_at + quote)

            def label_in(s, j, offset=0):
                for ml in rx.finditer(s):
                    if owner(j, offset + ml.start()) != owner(idx, m.start()):
                        continue
                    if literal_context.get(offsets[j] + offset + ml.start(1) - 1) != id_context:
                        continue
                    label = _rs_unescape(ml.group(1))
                    if _rs_label_ok(label):
                        return label.strip()
                return None

            found = None
            span = _rs_inline_span(shapes[idx], m.start())
            if span is not None:
                # An inline struct -- `Ref { id: "..", label: ".." }`, opened and
                # closed on this line -- keeps its fields to itself. It never
                # looks at another line, and structs nested inside it are
                # blanked so their labels are not read as its own.
                inner = line[span[0] + 1:span[1]]
                found = label_in(_rs_blank_inline(inner, shapes[idx][span[0] + 1:span[1]]),
                                 idx, span[0] + 1)
            else:
                found = label_in(_rs_blank_inline(line, shapes[idx]), idx)
                if found is None:
                    ind = indents[original]
                    for direction in (1, -1):
                        for step in range(1, 4):
                            j = idx + direction * step
                            if not (0 <= j < len(lines)):
                                break
                            cand = lines[j]
                            if not cand.strip():
                                continue
                            if indents[original + j - idx] != ind:
                                break
                            # Inline structs on a neighbouring line are blanked
                            # first: neither their label nor their id is ours.
                            flat = _rs_blank_inline(cand, shapes[j])
                            # A line that LEADS with an id of the same stem is a
                            # sibling and owns what follows. An id nested inside
                            # an inline struct further along the line is not a
                            # sibling -- stopping there dropped the outer pair
                            # and let the nested id take the outer label, a real
                            # mismatch reported clean. Found in review too.
                            if rx_lead_id.match(flat.lstrip()):
                                break
                            found = label_in(flat, j)
                            if found:
                                break
                        if found:
                            break
            if found:
                out.append((curie, found, rel, lineno(line_at), None))
                field_off.add(line_at + m.start(2))

    # ── ACCOUNTING, one pass, by position ──────────────────────────────────────
    # Every identifier with a known prefix that sits inside ANY string literal
    # (plain, raw, byte, C) or ANY comment is an occurrence. It ends in exactly
    # one place: PAIRED, if it is the whole value of a token that a reader above
    # paired with a label; otherwise UNCHECKED, and printed as NOT checked.
    #
    # This replaces two loops that asked, shape by shape, "was this one already
    # handled?". Five review rounds each found a shape for which the answer was
    # wrongly yes: a JSON key, escaped JSON, an id at the start of a longer
    # string, raw byte strings, raw C strings. The question is no longer asked.
    # An occurrence is found by a search of the text, independent of how the
    # readers tokenise, and is paired only by an exact positional match. A shape
    # nobody has thought of yet is therefore counted, not dropped.
    #
    # Whole ordinary string tokens also cover identifiers split by a
    # continuation. A bare line break or a leading letter still hides an id.
    # Where the lexer lost its place, everything after that point is searched.
    regions = lits + spans
    if lost_at is not None:
        # The lexer lost its place (a string or comment that never closes). From
        # there to the end of the file it cannot say what is a string, so all of
        # it is searched: an identifier after the break is counted, not dropped.
        regions = regions + [(lost_at, len(text))]
    regions = sorted(regions)
    merged = []
    for a_, b_ in regions:
        if merged and a_ <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], b_)
        else:
            merged.append([a_, b_])
    # Where each token's VALUE starts in the text, for tokens that are an identifier
    # and nothing else. A raw string's value starts after r, its hashes and the quote.
    id_at = {}
    for t in toks:
        if re.fullmatch(RS_CURIE_RE, t[2]) is None:
            continue
        v0 = t[0] + 1
        if t[4]:
            while text[v0 - 1] != '"':
                v0 += 1
        while text[v0] in _PADCH or text[v0].isspace():     # space after the quote is not the identifier
            v0 += 1
        id_at[v0] = t

    def count_id(off, c, paired):
        RS_IDS["occurrences"] += 1
        if paired:
            RS_IDS["paired"] += 1
        else:
            RS_IDS["unchecked"] += 1
            RS_OCC.add((rel, off, 0, c))

    # A continuation may split the prefix, leaving no searchable head,
    # or leave only a fragment. Replace any such hits with the whole id.
    continued = set()
    for at, t in id_at.items():
        if (not t[4] and t[3] >= 0 and "\n" in text[at:t[1]]
                and t[2].partition(":")[0].upper() in PREFIX_ONTOLOGY):
            count_id(at, t[2], t[0] in paired_off)
            for pos, _, _ in _ids_in(text, at, t[1], False):
                continued.add(pos)
    for a_, b_ in merged:
        for at, written, c in _ids_in(text, a_, b_, False):
            if at in continued:
                continue
            tk = id_at.get(at)
            # PAIRED, by position and nothing looser: the chain readers paired the
            # token whose value starts exactly here (id_at holds only tokens that
            # are an identifier and nothing else), or the struct-field reader
            # matched the identifier at exactly this offset.
            # The underscore spelling (written is None) is never paired.
            paired = written is not None and (
                (tk is not None and tk[0] in paired_off) or at in field_off)
            count_id(at, c, paired)

# ── JavaScript / TypeScript, and Markdown ────────────────────────────────────
# Written after a run on a real TypeScript project read 187 files and found no
# pair, where a reading by hand found 37 and four of them wrong. The shapes are
# the ones in that project, and each is bounded on purpose:
#
#   object literal     { id: 'HP:0001250', label: 'Seizure', selected: false }
#                      hpoId: '...' with hpoLabel: '...' anywhere in the SAME object
#   call arguments     ontologyClass('HP:0001250', 'Seizure')
#   builder chain      .setId('HP:0001250').setLabel('Seizure')
#   id-keyed table     'HP:0000006': 'AD',   // Autosomal dominant inheritance
#   comment            Mild: 'observed;HP:0012825',   // Mild (HP:0012825)
#   Markdown link      [Ventricular septal defect HP:0001629](https://...)
#   Markdown fences    the script shapes above, inside ```ts / ```js / ```json / bare
#
# Each is narrowed until what sits beside the identifier is a name and not just
# some text. A first version was not, and a review made nine false pairs from
# ordinary code (`parentLabel`, `track('HP:1', 'click')`, `// See the term (HP:1)`):
#
#   - A label key is `label` or `name`. A longer key (`hpoLabel`, `diseaseName`)
#     counts only when what comes before it matches what comes before `id`
#     (`hpoId`). `parentLabel` beside `id` is someone else's label.
#   - A call is read only when the function's name says it makes a term
#     (_SC_TERM_CALL), and only with exactly two string arguments.
#   - A `// Name (ID)` comment is read only at the end of a line of code that
#     itself contains that ID. A comment standing alone is prose.
#   - A template string with `${...}` in it is not a literal and is never a label.
#
# A bare name may be UI metadata. Exclude button handles only from that
# key, keeping explicit labels. A legacy annotation describes the entry,
# so check its value when it contains more than a one-character code.
# Markdown link text before an id may still be prose.
#
# NOT read: a pair split between two statements; `id = '...'` assignments; a
# table from an identifier to its label with no comment ('HP:1': 'Seizure' is
# not told apart from 'HP:1': 'AD'); .html, .vue and .svelte files, which are
# not opened at all.
#
# ACCOUNTING, as for Rust and for the same reason: every identifier with a known
# prefix in the file is an occurrence, found by a search of the raw text that
# does not depend on the lexer. It is PAIRED only if a reader paired the
# identifier at exactly that offset. Everything else is counted and printed as
# NOT checked. The prefix must be spelled as the ontology spells it (`HP:`), or
# in any case when a digit follows (`hp:0001250`): `so:string` is a TypeScript
# parameter and `go:embed` is prose. Not seen: an identifier written with an
# escape inside it ('HP\x3a0001250'), because the search is on the text as written.
SCRIPT_EXTS = (".ts", ".tsx", ".js", ".jsx", ".mjs", ".cjs", ".mts", ".cts")
MARKDOWN_EXTS = (".md", ".mdx", ".markdown")
SC_IDS = {"occurrences": 0, "paired": 0, "unchecked": 0}
SC_OCC = set()      # (file, offset, 0, identifier): one per occurrence NOT paired

_JS_TOK = re.compile(r'''
  (?P<ws>\s+)
 |(?P<lc>//[^\n]*)
 |(?P<bc>/\*.*?\*/)
 |(?P<sq>'(?:[^'\\\n]|\\\r\n|\\.)*')
 |(?P<dq>"(?:[^"\\\n]|\\\r\n|\\.)*")
 |(?P<w>[A-Za-z_$][\w$]*)
 |(?P<n>\d[\w.]*)
 |(?P<p>.)
''', re.S | re.X)
_JS_REGEX_FLAGS = re.compile(r"[A-Za-z]*")


def _js_regex_end(text, s, b, failed):
    """text[s] is a slash. -> the offset just past the regular expression literal
    that starts there, or None. Read in one walk: a body with at least one
    character, `\\x` pairs and `[...]` classes, closed by a `/` on the same line.
    A walk that fails marks every place it passed (and whether that was inside a
    class), so a later one stops at the first of them: a line full of `(/[` is
    read once, not once for every slash. No length is too long."""
    if s + 1 >= b or text[s + 1] in "*/":
        return None
    j, inside, seen = s + 1, 0, []
    while j < b and text[j] != "\n":
        place = 2 * j + inside
        if place in failed:
            break
        seen.append(place)
        ch = text[j]
        if ch == "\\":
            if j + 1 >= b or text[j + 1] == "\n":
                break
            j += 2
            continue
        if inside:
            if ch == "]":
                inside = 0
        elif ch == "[":
            inside = 1
        elif ch == "/":
            return _JS_REGEX_FLAGS.match(text, j + 1, b).end()
        j += 1
    failed.update(seen)
    return None


# A slash starts a regular expression, not a division, after one of these.
_JS_RE_AFTER_P = frozenset("(,=:[!&|?{};+-*%<>~^")
_JS_RE_AFTER_W = frozenset(("return", "typeof", "case", "in", "of", "do", "else", "void",
                            "delete", "throw", "new", "instanceof", "yield", "await"))
_JS_ESC = re.compile(r'\\(?:u\{([0-9A-Fa-f]{1,6})\}|u([0-9A-Fa-f]{4})|x([0-9A-Fa-f]{2})|(\r\n|[\s\S]))')
_JS_ESC_CH = {"n": " ", "t": " ", "r": " ", "f": " ", "v": " ", "b": "", "0": ""}


def _js_unescape(s):
    if "\\" not in s:
        return s

    def one(m):
        h = m.group(1) or m.group(2) or m.group(3)
        if h:
            try:
                return chr(int(h, 16))
            except (ValueError, OverflowError):
                return ""
        ch = m.group(4)
        if ch in ("\n", "\r", "\r\n"):
            return ""                     # a backslash at the end of a line joins the lines
        return _JS_ESC_CH.get(ch, ch)
    return _JS_ESC.sub(one, s)


def _js_template_end(text, i, b, dead):
    """text[i] is a backtick. -> the offset just past its closing backtick, or None."""
    j = i + 1
    while j < b:
        ch = text[j]
        if ch == "\\":
            j += 2
        elif ch == "`":
            return j + 1
        elif ch == "$" and text.startswith("${", j):
            j = _js_subst_end(text, j + 2, b, dead)
            if j is None:
                return None
        else:
            j += 1
    return None


def _js_subst_end(text, j, b, dead):
    """j is just past `${`. -> the offset just past the brace that closes it, or None."""
    depth = 1
    while j < b:
        ch = text[j]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return j + 1
        elif ch in "'\"":
            if j >= dead.get(ch, 0):
                m = _JS_TOK.match(text, j, b)
                if m.lastgroup in ("sq", "dq"):
                    j = m.end()
                    continue
                eol = text.find("\n", j, b)     # none closes before the line ends
                dead[ch] = b if eol < 0 else eol
        elif ch == "`":
            j = _js_template_end(text, j, b, dead)
            if j is None:
                return None
            continue
        j += 1
    return None


def _js_string(text, s, e, value):
    """A string token. An identifier with space around it inside its quotes is the
    identifier: the value is stripped, and the start moves so that start + 1 is
    where the identifier begins (when the space is written out, not escaped)."""
    plain = _unpad(value, RS_CURIE_RE)
    if plain is value:
        return ("s", s, e, value)
    lead = len(value) - len(_ltrim(value))
    return ("s", s + lead if text.startswith(value[:lead], s + 1) else s, e, plain)


def _js_lex(text, a=0, b=None, rel=None):
    """-> (tokens, comments).

    token   = (kind, start, end, value): 's' a string with its escapes resolved,
              'x' a template string with ${...} in it (not a literal),
              'w' a word, 'n' a number, 'r' a regular expression, 'p' one character.
    comment = (start, end, is_line_comment).
    Where it loses its place it says so and skips: to the end of the line for a
    string, to the end of the text for a template or a block comment.
    rel=None means do not warn: a Markdown fence is only guessed to be script."""
    if b is None:
        b = len(text)
    toks, comments = [], []

    def lost(at, what):
        if rel is not None:
            RS_LEX_WARN.append("%s:%d: %s" % (rel, text.count("\n", 0, at) + 1, what))

    i, prev, dead, no_regex = a, None, {}, set()
    while i < b:
        m = _JS_TOK.match(text, i, b)
        k, s, e = m.lastgroup, m.start(), m.end()
        if k == "ws":
            i = e
            continue
        if k in ("lc", "bc"):
            comments.append((s, e, k == "lc"))
            i = e
            continue
        if k in ("sq", "dq"):
            prev = _js_string(text, s, e, _js_unescape(text[s + 1:e - 1]))
        elif k in ("w", "n"):
            prev = (k, s, e, m.group())
        else:
            ch = m.group()
            if ch == "`":
                end = _js_template_end(text, s, b, dead)
                if end is None:
                    lost(s, "template string never closes")
                    break
                # with ${...} in it, it is an expression, not a literal: kind 'x'
                prev, e = ("x" if "${" in text[s:end] else "s", s, end, text[s + 1:end - 1]), end
                if prev[0] == "s":
                    prev = _js_string(text, s, end, prev[3])
            elif ch in "'\"":
                eol = text.find("\n", s, b)
                eol = b if eol < 0 else eol
                lost(s, "string does not close on its line")
                i = eol
                continue
            elif ch == "/" and text.startswith("/*", s):
                lost(s, "block comment never closes")
                break
            else:
                r = None
                if ch == "/" and (prev is None
                                  or (prev[0] == "p" and prev[3] in _JS_RE_AFTER_P)
                                  or (prev[0] == "w" and prev[3] in _JS_RE_AFTER_W)):
                    r = _js_regex_end(text, s, b, no_regex)
                if r is not None:
                    prev, e = ("r", s, r, ""), r
                else:
                    prev = ("p", s, e, ch)
        toks.append(prev)
        i = e
    return toks, comments


def _sc_known(curie):
    return curie.partition(":")[0].upper() in PREFIX_ONTOLOGY


_SC_FULL = re.compile(RS_CURIE_RE + r"\Z")
# A function whose name says it makes a term: ontologyClass, OntologyClass, TermId, hpoTerm ...
_SC_TERM_CALL = re.compile(r"ontology|term|curie|concept|phenotyp|disease|hpo", re.I)
_SC_PAREN_ID = re.compile(r"\([ \t]*(" + RS_CURIE_RE + r")[ \t]*\)\.?[ \t\r]*\Z")


def _sc_comment_paren(text, cs, ce):
    """The line comment text[cs:ce] that ends `Name (ID)`. -> (name, ID, offset of
    the ID), or None. The name is all that stands between the slashes and the
    first bracket, at most 120 characters, with the blanks around it dropped.
    With nothing but blanks there, the name is the last blank; with nothing at
    all, the last `/` or `!` after `//`. Such a name has no letter and is never
    judged, but the comment still names an ID, so a table entry that ends with it
    does not take it as its label. Read once, whatever the length."""
    if not text.startswith("//", cs):
        return None
    bracket = text.find("(", cs + 2, ce)
    if bracket < 0:
        return None
    tail = _SC_PAREN_ID.match(text, bracket, ce)
    if not tail:
        return None
    before = text[cs + 2:bracket]
    if ")" in before or "\n" in before:
        return None
    after_slashes = before.lstrip("/!")
    name = after_slashes.strip(" \t") or after_slashes[-1:] or before[-1:]
    if not name or len(name) > 120:
        return None
    return name, tail.group(1), tail.start(1)


_SC_COMMENT_BODY = re.compile(r"//[/!]*[ \t]*((?:.*[^ \t\r])?)[ \t\r]*\Z", re.S)


def _script_pairs(text, lexed, rel, out, paired, line_of):
    toks, comments = lexed
    n = len(toks)
    cstarts = [c[0] for c in comments]

    def is_p(j, chars):
        return 0 <= j < n and toks[j][0] == "p" and toks[j][3] in chars

    def is_w(j, word):
        return 0 <= j < n and toks[j][0] == "w" and toks[j][3] == word

    def is_s(j):
        return 0 <= j < n and toks[j][0] == "s"

    def emit(curie, at, label, alt=None):
        label = " ".join(label.split())
        alt = " ".join(alt.split()) if alt else None
        if not label:
            label, alt = alt, None
        if not label:
            return
        out.append((curie, label, rel, line_of(at), alt if alt and alt != label else None))
        paired.add(at)

    def close_object(props):
        ids, labels = [], []
        for key, val, k in props:
            kv, vv = key[3], val[3]
            if key[0] == "s" and _SC_FULL.match(kv) and _sc_known(kv):
                # id-keyed table: the label is the comment that ends the line
                j = k + 3
                if is_p(j, ","):
                    j += 1
                ci = bisect.bisect_left(cstarts, val[2])
                if ci == len(comments):
                    continue
                cs, ce, is_line = comments[ci]
                if (not is_line or line_of(cs) != line_of(val[2] - 1)
                        or (j < n and toks[j][1] < cs)
                        or _sc_comment_paren(text, cs, ce)):
                    continue
                comment = _SC_COMMENT_BODY.match(text, cs, ce).group(1)
                if comment.lower() == "legacy":
                    if len(vv.strip()) > 1:
                        emit(kv, key[1] + 1, vv)
                else:
                    emit(kv, key[1] + 1, comment, vv)
                continue
            low = kv.lower()
            if (low.endswith("id") or low.endswith("curie")) and _SC_FULL.match(vv):
                stem = low[:-2] if low.endswith("id") else low[:-5]
                ids.append((stem.rstrip("_-"), val))
            elif low.endswith("label"):
                labels.append((low[:-5].rstrip("_-"), val))
            elif low == "name" and re.fullmatch(r"btn-[a-z0-9]+(?:-[a-z0-9]+)*", vv):
                continue
            elif low.endswith("name"):
                labels.append((low[:-4].rstrip("_-"), val))
        for stem, val in ids:
            cands = [l for l in labels if l[0] == stem and l[1][3].strip()]
            if not cands and len(ids) == 1:
                # termId beside a bare `label`: yes. id beside `parentLabel`: no.
                cands = [l for l in labels if l[0] == "" and l[1][3].strip()]
            if len(cands) in (1, 2):
                emit(val[3], val[1] + 1, cands[0][1][3], cands[1][1][3] if len(cands) == 2 else None)

    stack = []
    for k, t in enumerate(toks):
        if t[0] == "p" and t[3] in "{[(":
            if (t[3] == "(" and k > 0 and toks[k - 1][0] == "w" and _SC_TERM_CALL.search(toks[k - 1][3])
                    and is_s(k + 1) and is_p(k + 2, ",") and is_s(k + 3) and is_p(k + 4, ")")
                    and _SC_FULL.match(toks[k + 1][3])
                    and toks[k + 3][3].strip() not in ("", "label", "id", "type")):
                emit(toks[k + 1][3], toks[k + 1][1] + 1, toks[k + 3][3])
            stack.append((t[3], []))
        elif t[0] == "p" and t[3] in "}])":
            if stack:
                opener, props = stack.pop()
                if opener == "{":
                    close_object(props)
        elif (t[0] in ("w", "s") and stack and stack[-1][0] == "{" and is_p(k - 1, "{,")
              and is_p(k + 1, ":") and is_s(k + 2)
              and (k + 3 >= n or is_p(k + 3, ",}") or is_w(k + 3, "as"))):
            stack[-1][1].append((t, toks[k + 2], k))
        elif (is_w(k, "setId") and is_p(k + 1, "(") and is_s(k + 2) and is_p(k + 3, ")")
              and is_p(k + 4, ".") and is_w(k + 5, "setLabel") and is_p(k + 6, "(")
              and is_s(k + 7) and is_p(k + 8, ")") and _SC_FULL.match(toks[k + 2][3])):
            emit(toks[k + 2][3], toks[k + 2][1] + 1, toks[k + 7][3])
    for opener, props in stack:          # an object the text never closes is still read
        if opener == "{":
            close_object(props)

    for cs, ce, is_line in comments:
        if not is_line:
            continue
        found = _sc_comment_paren(text, cs, ce)
        if found and _sc_known(found[1]) and re.search(r"[A-Za-z]", found[0]):
            name, curie, at = found
            bol = text.rfind("\n", 0, cs) + 1
            if curie in text[bol:cs]:           # the code this comment ends names the same id
                emit(curie, at, name)


def _line_finder(text):
    starts = [0] + [m.end() for m in re.finditer(r"\n", text)]
    return lambda off: bisect.bisect_right(starts, off)


def _sc_account(text, rel, paired):
    for off, written, c in _ids_in(text, 0, len(text), False, broad=rel.lower().endswith(MARKDOWN_EXTS)):
        # Noncanonical numeric spellings also occur as JS properties.
        # Keep explicit pairs even with malformed local parts. Do not
        # impose a fixed width on variable-length vocabularies.
        if written is not None and off not in paired:
            prefix, _, local = c.partition(":")
            if prefix not in _RS_EXACT_PREFIX and rel.lower().endswith(SCRIPT_EXTS):
                if not any(ch.isdigit() for ch in local):
                    continue
                if (prefix.upper() in {"HP", "GO", "SO"}
                        and local.isdigit() and len(local) != 7):
                    continue
        SC_IDS["occurrences"] += 1
        if off in paired:
            SC_IDS["paired"] += 1
        else:
            SC_IDS["unchecked"] += 1
            SC_OCC.add((rel, off, 0, c))


YAML_IDS = {"occurrences": 0, "paired": 0, "unchecked": 0}
YAML_OCC = set()    # (file, offset, 0, identifier): one per occurrence NOT paired


def _yaml_account(text, rel, paired):
    """Every identifier with a known prefix written anywhere in a YAML file is an
    occurrence, found by a search of the text and not by the reader. It is PAIRED
    only if the reader paired the identifier at exactly that offset; otherwise it
    is counted and printed as NOT checked. So a layout the reader does not know
    (a flow mapping, a key other than `id`, a label four lines away) is counted,
    not dropped."""
    for off, written, c in _ids_in(text, 0, len(text), False, broad=True):
        YAML_IDS["occurrences"] += 1
        if off in paired:
            YAML_IDS["paired"] += 1
        else:
            YAML_IDS["unchecked"] += 1
            YAML_OCC.add((rel, off, 0, c))


def extract_script(text, rel, out):
    paired = set()
    lexed = _js_lex(text, 0, len(text), rel)
    _script_pairs(text, lexed, rel, out, paired, _line_finder(text))
    _sc_account(text, rel, paired)


_MD_FENCE = re.compile(r" {0,3}(`{3,}|~{3,})[ \t]*([\w.+#-]*)")
_MD_SCRIPT_LANGS = frozenset(("", "js", "javascript", "ts", "typescript", "jsx", "tsx",
                              "mjs", "cjs", "json", "json5", "jsonc"))
_MD_LINK = re.compile(r"\[([^\[\]]{1,200}?)[ \t\r\n]+\(?(" + RS_CURIE_RE + r")\)?[ \t\r\n]*\]\(")


def extract_markdown(text, rel, out, paired):
    """Adds to what the line readers found. `paired` already holds their offsets."""
    line_of = _line_finder(text)
    pos, fence, body_at = 0, None, 0
    in_comment = False
    prose = False       # the line before belongs to a paragraph this line may carry on
    prev = ""           # that line
    for number, line in enumerate(text.splitlines(True), 1):
        m = _MD_FENCE.match(line)
        if fence is None:
            if in_comment:
                in_comment = "-->" not in line
                prose = False
            elif m:
                fence, body_at = (m.group(1)[0], len(m.group(1)), m.group(2).lower()), pos + len(line)
                prose = False
            else:
                in_comment = line.rfind("<!--") > line.rfind("-->")
                body = line.rstrip("\r\n")
                lead = body.lstrip()
                # A list item, a table row or a heading begins something; any other
                # line right after text carries that paragraph or list item on.
                begins = (not lead or _LIST_MARK.match(body) or lead.startswith("|")
                          or _MD_HEADING.match(body) or lead.startswith(("<", ">")))
                _annotation(body, pos, number, rel, out, paired,
                            carried=bool(prose and not begins and not _ENDS_ID.search(prev)))
                # Not text a paragraph goes on from: a heading, a table row, a whole-line
                # comment, a setext underline or a rule.
                prose = bool(lead) and not (_MD_HEADING.match(body) or lead.startswith("|")
                                            or _MD_BREAK.match(body))
                prev = body
        elif m and m.group(1)[0] == fence[0] and len(m.group(1)) >= fence[1] and not m.group(2):
            if fence[2] in _MD_SCRIPT_LANGS:
                _script_pairs(text, _js_lex(text, body_at, pos, None), rel, out, paired, line_of)
            fence = None
        pos += len(line)
    for m in _MD_LINK.finditer(text):
        if _sc_known(m.group(2)) and re.search(r"[A-Za-z]", m.group(1)):
            out.append((m.group(2), " ".join(m.group(1).split()), rel, line_of(m.start(2)), None))
            paired.add(m.start(2))
    _sc_account(text, rel, paired)


# Explicit name syntax admits short names and field words too.
EXPLICIT = set()
CODE_EXTS = ("java", "kt", "py", "proto", "rst", "json")
DATA_IDS = {ext: dict(occurrences=0, paired=0, unchecked=0)
            for ext in ("tsv", "obo", "txt", *CODE_EXTS)}
DATA_OCC = {ext: set() for ext in DATA_IDS}


# Pairs whose text may not start at the name: `name [ID]` has its name before the
# bracket and `ID ! name` has its name before a note. Each is kept with the way
# its text may run past the name: "end" (it may begin before) or "begin" (it may
# go on after). A pair a reader is sure of (a name field, a table cell, a whole
# YAML value) is in CERTAIN too, and then the text is judged as written.
UNCERT = {}
CERTAIN = set()
EMITS = {}      # key -> how many pairs _explicit made for it


# A comment that is no name. Kept short on purpose: real names begin with "I"
# (I band, I-cell disease) or with "Note" and "Review".
_NOTE = re.compile(r"(?:TODO|FIXME|NOTE|CHECK|VERIFY|REVIEW)\b|(?i:(?:todo|fixme|note|check|verify|review):)"
                   r"|(?:[Ss]ee|use|[Uu]sing|[Ww]e|[Tt]h(?:is|ese|ey)|[Ii]t|[Cc]ompare|[Ff]or example)\s|e\.g\.|!")


def _explicit(out, paired, rel, number, off, ident, name, mode=None):
    name = name.strip()
    # An editorial instruction or a second identifier supplies no name.
    if mode == "begin" and (_NOTE.match(name) or _RS_PREFIX_AT.search(name)):
        return
    if name and off not in paired:
        out.append((ident, name, rel, number))
        key = (ident, name, rel)
        EXPLICIT.add(key)
        paired.add(off)
        EMITS[key] = EMITS.get(key, 0) + 1
        if mode:
            UNCERT.setdefault(key, {}).setdefault(mode, number)
        else:
            CERTAIN.add(key)


def _count_id(ext, curie, paired):
    counts = DATA_IDS[ext]
    counts["occurrences"] += 1
    counts["paired" if paired else "unchecked"] += 1
    if not paired:
        DATA_OCC[ext].add(curie)


def _data_account(text, rel, paired, ext, ignored=()):
    for off, _, c in _ids_in(text, 0, len(text), False, broad=True):
        if off not in ignored:
            _count_id(ext, c, off in paired)


def _code_account(text, rel, paired, literals=None, embedded=None):
    """Search even the parts no reader understood. A decoded literal takes
    the place of its source span. Embedded pairs use offsets within that value."""
    ext = rel.rsplit(".", 1)[1].lower()
    start = 0
    for pos, (end, value) in sorted((literals or {}).items()):
        for off, _, c in _ids_in(text, start, pos, False):
            _count_id(ext, c, off in paired)
        start = end
        if value is None:   # continuation of a joined identifier
            continue
        decoded = _ids_in(value, 0, len(value), False)
        # Implicit concatenation can erase a word boundary between
        # independently written identifiers. Keep at least the raw count.
        raw = _ids_in(text, pos, end, False)
        inside = embedded.get(pos, ()) if embedded else ()
        lead = len(value) - len(_ltrim(value))     # the identifier may stand after its padding
        for off, _, c in decoded:
            _count_id(ext, c, (off == lead and pos in paired) or off in inside)
        for _, _, c in raw[len(decoded):]:
            _count_id(ext, c, False)
    for off, _, c in _ids_in(text, start, len(text), False):
        _count_id(ext, c, off in paired)


_TSV_COLUMNS = [(p + "id", p + "label", p + "name")
                for p in ("subject_", "object_", "predicate_", "")]
_TSV_MIN_FITS = 3
_TSV_FIT_THRESHOLD = 0.5     # strictly greater than this fraction of distinct IDs, and of distinct spellings
TSV_UNPROVEN = []
TSV_JUDGED = {}              # reuse the exact comparison made while voting


class _NameColumn:
    """Evidence belongs to one column under one header, before file deduplication."""
    def __init__(self, name):
        self.name = name
        self.rows = []

    def finish(self, rel, line, count, paired, out):
        # A matching occurrence gives the ID one vote, even if another occurrence
        # is wrong. Keep both spellings so the wrong one still gets a verdict.
        speaking, fits, missing = set(), set(), set()
        results = {}
        for ident, value, number, off in self.rows:
            key = (ident, value)
            if key in results or _not_id_shape(ident):
                continue
            answer = resolve(ident)
            verdict, note = _judge(*answer, _explicit_norm, value)
            results[key] = (answer[1], verdict, note)
            if verdict == "UNRESOLVED":
                # Asking again cannot help here (a private prefix, no such term):
                # the row says nothing. Only a lookup that failed leaves a doubt.
                if not note.startswith(("unknown-prefix:", "term-not-found", "term-has-no-label")):
                    missing.add(ident)
            else:
                speaking.add(ident)
                if verdict in ("OK", "SYNONYM", "OBSOLETE"):
                    fits.add(ident)

        # Many samples of one term share its ID: count the spellings too.
        # A spelling, like an ID, votes once even when used in several pairs.
        good = {s for (_, s), (_, v, _) in results.items() if v in ("OK", "SYNONYM", "OBSOLETE")}
        known = {s for ident, s in results if ident in speaking}
        pending = {s for ident, s in results if ident in missing}
        said = len(known | pending)

        def proven(ids, spellings):
            return (ids >= _TSV_MIN_FITS and ids > _TSV_FIT_THRESHOLD * (len(speaking) + len(missing))
                    and spellings > _TSV_FIT_THRESHOLD * said)

        # Decide only if the best and worst possible outcomes agree.
        if not proven(len(fits) + len(missing), len(good | pending)):
            # Name the count that decided: identifiers, or else spellings.
            fit, resolved = len(fits), len(speaking)
            if proven(len(fits) + len(missing), said):
                fit, resolved = len(good), len(known)
            TSV_UNPROVEN.append(dict(file=rel, line=line, column=self.name, rows=count,
                                     fit=fit, resolved=resolved))
            return False
        if not proven(len(fits), len(good)):
            for ident, value, number, off in self.rows:
                UNREAD_PAIRS.append((ident, value, rel, number, "name-column-undecided"))
                paired.add(off)
            return True

        TSV_JUDGED.update(results)
        # TSV cells cannot also be uncertain prose. Keep one site per spelling
        # as in file deduplication, but account for every occurrence.
        for ident, value, number, off in self.rows:
            paired.add(off)
            key = (ident, value, rel)
            if key not in EXPLICIT:
                EXPLICIT.add(key)
                out.append((ident, value, rel, number))
        return True


TSV_UNREAD = []     # (file, line): a row whose cells could not be told apart


def _tsv_quoted(text, i):
    """text[i] is a quote that opens a cell. -> ("ok", the offset just past its
    closing quote), ("text", None) when a quote inside it is followed by anything
    but a tab or a line end on that line (`"ground" soil`), or ("open", None)
    when no valid closing quote follows. A doubled quote is one quote."""
    j = i + 1
    while True:
        k = text.find('"', j)
        if k < 0:
            return "open", None
        if text.startswith('"', k + 1):
            j = k + 2
            continue
        if text[k + 1:k + 2] in ("", "\t", "\n") or text.startswith("\r\n", k + 1):
            return "ok", k + 1
        # A stray quote on a later line cannot turn the opening line
        # into a complete, unquoted cell. Resume on the next physical row.
        if text.find("\n", i, k) >= 0:
            return "open", None
        return "text", None


_TSV_STOP = re.compile(r"[\t\n]")


def _tsv_row(text, p):
    """The row that starts at text[p]. One line is one row, unless a properly
    quoted cell holds a line break. A quote inside an unquoted cell, or a cell that
    starts with a quote and goes on after it, is text. -> (cells, end): cells is
    [(value, offset of the value in text)], or None when a cell opens a quote that
    nothing closes (where its cells begin and end is not known); end is where the
    next row starts."""
    n, cells, i = len(text), [], p
    while True:
        if text.startswith('"', i):
            kind, close = _tsv_quoted(text, i)
            if kind == "open":
                eol = text.find("\n", i)
                return None, n if eol < 0 else eol + 1
            if kind == "ok":
                value = text[i + 1:close - 1].replace('""', '"')
                cells.append((value, i + 1 + len(value) - len(_ltrim(value))))
                if text.startswith("\t", close):
                    i = close + 1
                    continue
                return cells, close + (2 if text.startswith("\r\n", close) else 1 if close < n else 0)
        stop = _TSV_STOP.search(text, i)
        j = n if stop is None else stop.start()
        value = text[i:j]
        end = n if stop is None else stop.end()
        if stop is None or stop[0] == "\n":
            value = value[:-1] if value.endswith("\r") else value
        cells.append((value, i + len(value) - len(_ltrim(value))))
        if stop is not None and stop[0] == "\t":
            i = end
            continue
        return cells, end


_TSV_TYPE = re.compile(r"[\w.-]+:string(?:\[\])?", re.I)


def _tsv_type(value):
    prefix = value.strip().partition(":")[0]
    return (prefix.upper() not in PREFIX_ONTOLOGY and prefix not in MAP_PREFIXES
            and _TSV_TYPE.fullmatch(value.strip()))


def _tsv_header(cells):
    # A concatenated export can reorder the same fields. A data row
    # containing an identifier never defines a layout.
    names = {v.strip().lower() for v, _ in cells}
    # The word "label" alone may be a value; an id column is what makes a header.
    return (any(key in names for key, _, _ in _TSV_COLUMNS)
            # `names:string[]` is a typed column of a graph export, not an identifier
            and not any(_ids_in(v, 0, len(v), False, broad=True) for v, _ in cells
                        if not _tsv_type(v)))


def _tsv_list(ident, label):
    if "|" not in label and ";" not in label:
        return False
    # A separator may be literal punctuation. Require the whole spelling,
    # including punctuation, before reading it as one name.
    verdict, _ = _judge(*resolve(ident), str.casefold, label)
    return verdict not in ("OK", "SYNONYM", "OBSOLETE", "UNRESOLVED")


def extract_tsv(text, rel, out):
    paired, types = set(), set()
    columns, header = [], []
    candidates, pending = [], []
    line = count = 0

    unread_lines = set()

    def unread(number, raw, bad):
        # Several independently proven columns can reject the same row.
        if number not in unread_lines:
            TSV_UNREAD.append((rel, number))
            unread_lines.add(number)
        for off, _, ident in bad:
            UNREAD_PAIRS.append((ident, raw, rel, number, "row-not-read"))
            paired.add(off)

    def finish_table():
        checked = {col for col in candidates if col.finish(rel, line, count, paired, out)}
        for number, raw, bad, col in pending:
            if checked and (col is None or col in checked):
                unread(number, raw, bad)

    lost = False        # a later header without a label column: say so, row by row
    p, n = 0, len(text)
    number, counted = 1, 0
    while p < n:
        number += text.count("\n", counted, p)
        counted = p
        # A concatenated export may start with its own byte order mark,
        # including before a quoted header cell.
        if text[p] == "\ufeff":
            p += 1
            if p == n:
                break
        if text[p] == "#" or text[p] in "\r\n":
            # A comment is a physical line, whatever quotes are in it. So is an empty one.
            eol = text.find("\n", p)
            p = n if eol < 0 else eol + 1
            continue
        cells, end = _tsv_row(text, p)
        bad = []
        if cells is not None and _tsv_header(cells):
            finish_table()
            header = [v.strip().lower() for v, _ in cells]
            types.update(off for v, off in cells if _tsv_type(v))
            lost, columns = lost or (bool(columns) and not candidates), []
            candidates, pending = [], []
            line, count = number, 0
            # Even an empty, duplicated or unpaired label rules out fallback.
            names = not lost and not any(label in header for _, label, _ in _TSV_COLUMNS)
            for key, label, name in _TSV_COLUMNS:
                if names:
                    label = name
                if label in header and key in header:
                    unique = header.count(key) == header.count(label) == 1
                    col = _NameColumn(label) if names else None
                    if col:
                        candidates.append(col)
                    columns.extend((i, header.index(label) if unique else None, col)
                                   for i, name in enumerate(header) if name == key)
            lost = lost and not columns
            p = end
            continue
        count += 1
        malformed = cells is None or lost
        if columns and not malformed:
            # A tab too many at the end, on the header or a row, is only an empty cell.
            named = max(i for i, v in enumerate(header) if v) + 1
            # Text under a blank header is a column of notes, unless a cell
            # of a pair is empty: then the row may have shifted.
            loose = named if any(k is not None and k < len(cells) and not cells[k][0].strip()
                                 for i, j, _ in columns for k in (i, j)) else len(header)
            malformed = any(v.strip() for v, _ in cells[loose:])
            if len(cells) < named:
                # Many exports leave off empty cells at the end. Read the row only
                # if every pair is complete and stands side by side: a cell lost in
                # between would let the next column slide into the name.
                malformed |= not all(j is not None and abs(i - j) == 1 and max(i, j) < len(cells) and cells[j][0].strip()
                                     and _SC_FULL.fullmatch(_trim(cells[i][0])) for i, j, _ in columns)
        if malformed:
            # Even surviving columns may have shifted. No cell is trustworthy.
            bad = _ids_in(text, p, end, False, broad=True)
        else:
            for i, j, col in columns:
                ident, off = cells[i]
                ident = _trim(ident)
                label = cells[j][0].strip() if j is not None else ""
                if (j is None or not _SC_FULL.fullmatch(ident) or _RS_PREFIX_AT.search(label)
                        or _tsv_list(ident, label)):
                    # Count the raw span, including doubled quotes. The
                    # offset of the next cell excludes its first nonblank.
                    stop = cells[i+1][1] if i+1 < len(cells) else end
                    ids = _ids_in(text, off, stop, False, broad=True)
                    if col and ids:
                        pending.append((number, " ".join(text[p:end].split())[:60], ids, col))
                    else:
                        bad.extend(ids)
                elif col:
                    if label:
                        col.rows.append((ident, label, number, off))
                else:
                    _explicit(out, paired, rel, number, off, ident, label)
        if malformed or bad:
            raw = " ".join(text[p:end].split())[:60]
            # Unclosed quotes were already reported even without a known layout.
            if candidates and cells is not None:
                pending.append((number, raw, bad, None))
            else:
                unread(number, raw, bad)

        p = end
    finish_table()
    _data_account(text, rel, paired, "tsv", types)


_BANG = re.compile(r"(?<![\w:])(" + RS_CURIE_RE + r")\s+!(?=\s)\s*")
_VALUE_START = re.compile(r"""^\s*(?:-\s+)?(?:(?:[\w.-]+(?: [\w.-]+)*|"[^"]+"|'[^']+'):\s+)?""")
# A qualifier has key=value. Other braces belong to the name: chemical names have them.
_QUALIFIER = re.compile(r"(?:\{[^{}]*=|(?<=\s)\{)[^{}]*\}\s*$")
_KEYED = re.compile(r"\w[\w .,()/'-]{0,60}(?::|\s[-\u2013\u2014])\s+")    # "Phenotype: ", "Seizures - "
_BRACKET = re.compile(r"(?<=\s)\[(" + RS_CURIE_RE + r")\](?!\()")
_DELIMITERS = r"[;|]|\[" + RS_CURIE_RE + r"\]\s*,|,(?=\s*" + RS_CURIE_RE + r"\s+!)"
_SEPARATOR = re.compile(r"\{[^{}]*\}|" + _DELIMITERS)
_MD_SEPARATOR = re.compile(r"\{[^{}|]*\}|" + _DELIMITERS)
_LIST_MARK = re.compile(r"^\s*(?:[-*+]|\d+[.)])\s+")
_PROSE = re.compile(r"^(?:see|use|using|we|this|these|here|compare|for example|the term|they|it|i|in this|refer to|example|e.g\.)\b"
                    r"|[.:?]\s|\b(?:is|are|was|were|includes?|called|contains?|observed|found|mentions?|describes?|shows?)\b", re.I)

# A description in YAML runs over lines: "for example garden [ENVO:1]" is not a name.
_LEAD_IN = re.compile(r"^(?:for example|for instance|e\.g\.|i\.e\.|such as|see|or|and)\s", re.I)

def _segment(value, start, number, rel, out, paired, quote, markdown, brackets):
    def emit(m, name, mode):
        if quote:
            name = _yaml_scalar(quote + name + quote)
        _explicit(out, paired, rel, number, start + m.start(1), m[1], name, mode)

    if markdown and value.count("{") != value.count("}"):
        return  # an incomplete qualifier cannot borrow from the next cell
    bang = _BANG.search(value)
    if bang:
        # Outside OBO there is no relation dictionary for a two-id comment.
        prefix = _LIST_MARK.sub("", re.sub(r"^\s*(?:>\s*)+", "", value[:bang.start()]))
        if prefix.strip() and not _KEYED.fullmatch(prefix.lstrip()):
            return
        name = _QUALIFIER.sub("", value[bang.end():])
        if not (markdown and "](" in name):
            emit(bang, name, "begin")
        return
    if not brackets:
        return
    m = _BRACKET.search(value)
    if not m or m[1].partition(":")[0].upper() in {"PMID", "PMCID", "PMC", "DOI", "ISBN"}:
        return
    # Without a delimiter after the bracket this may be a sentence fragment.
    if value[m.end():].strip() not in ("", "."):
        return
    prefix = value[:m.start()]
    name = prefix.strip()
    # Bracketed quantities, references and units are not safe name text.
    if re.search(r"\[\s*(?:\d[^][]*|[munpµk]?(?:g|l|m|s|mol|hz)|%)\s*\]$", name, re.I):
        return
    if markdown:
        name = _LIST_MARK.sub("", prefix).strip()
        if "," in name and _PROSE.search(name.partition(",")[0]):
            name = name.rpartition(",")[2].strip()
        # A balanced synonym in square brackets is part of the name.
        plain = re.sub(r"\[[^][():]*\]", "", name)
        if "](" in name or _PROSE.search(plain) or any(c in plain for c in ("[", "<", ">", "\x60", ":")):
            return
    if not _LEAD_IN.match(name) and not _RS_PREFIX_AT.search(name):
        emit(m, name, "end")


_MD_HEADING = re.compile(r" {0,3}#{1,6}[ \t]+")
_MD_BREAK = re.compile(r"\s*(?:<!--(?:.*-->|(?:(?!-->).)*)|=+|-{3,}|\*{3,}|_{3,})\s*\Z")
_MD_HEADING_CLOSE = re.compile(r"[ \t]+#+[ \t]*$")


def _annotation(line, start, number, rel, out, paired, yaml=False, carried=False):
    """Keep positions in the original scalar until after extracting the id.
    `carried` says this line carries on an earlier YAML scalar or Markdown
    paragraph: where its text began is not on this line, so a bracketed id is
    read only after a `;` or `|` on the same line."""
    markdown = rel.lower().endswith(MARKDOWN_EXTS)
    # Indented text is code, but an indented list item is a nested list.
    if markdown and ("`" in line or line.startswith(("    ", "\t")) and not _LIST_MARK.match(line)):
        return
    brackets = (yaml or markdown) and "[" in line
    if "!" not in line and not brackets:
        return
    quote = None
    if yaml:
        at = _VALUE_START.match(line).end()
        if re.fullmatch(r"""\s*(?:-\s+)?["']?id["']?:\s+""", line[:at], re.I):
            return  # a structured identifier field, not a free-text annotation
        line, start = line[at:], start + at
        if line.startswith(('"', "'")):
            quote = line[0]
            m = (_YAML_DQ if quote == '"' else _YAML_SQ).fullmatch(line)
            if not m:
                return
            line, start = m[1], start + 1
        else:
            line = re.split(r"(?<!\S)#", line, maxsplit=1)[0]
    elif markdown and _MD_HEADING.match(line):
        # A heading is a line of its own, and its text is a name's start.
        at = _MD_HEADING.match(line).end()
        line, start = _MD_HEADING_CLOSE.sub("", line[at:]), start + at
        line = line.partition("<!--")[0]
    elif line.lstrip().startswith(("#", "!", "//")):
        return
    else:
        line = line.partition("<!--")[0]
        if rel.lower().endswith(".txt"):
            line = re.split(r"(?<!\S)#", line, maxsplit=1)[0]
    # A comma delimits two annotations after a bracketed id or before
    # another bang pair. Else it may belong to the label itself.
    at = 0
    began = not carried     # a carried-on line has no start until a `;` or `|`
    separators = _MD_SEPARATOR if markdown else _SEPARATOR
    for sep in separators.finditer(line):
        # Consume qualifiers whole so their punctuation cannot split a name.
        if sep[0].startswith("{") or (sep[0] == "|" and not (yaml or markdown)):
            continue
        end = sep.end() - 1 if sep[0].startswith("[") else sep.start()
        _segment(line[at:end], start + at, number, rel, out, paired, quote, markdown,
                 brackets and began)
        at = sep.end()
        if sep[0] in (";", "|"):
            began = True
    _segment(line[at:], start + at, number, rel, out, paired, quote, markdown, brackets and began)


_OBO_ESCAPE = re.compile(r"\\(.)")
_OBO_CHARS = {"n": "\n", "t": "\t", "W": " "}


def _obo_unescape(value):
    return _OBO_ESCAPE.sub(lambda m: _OBO_CHARS.get(m[1], m[1]), value)


_OBO_KEY = r'(?:https?://[^\s="{}]+|[\w:.-]+)\s*='     # a short name or a full IRI
# Backslash protects one character in either form. An unquoted value must
# contain something besides whitespace. Leave trailing spaces to the delimiter.
_OBO_ATOM = r'(?:\\.|[^\s\\{}",!])'
_OBO_PAIR = _OBO_KEY + r'\s*(?:"(?:\\.|[^"\\])*"|' + _OBO_ATOM + r'(?:\s*' + _OBO_ATOM + r')*)'
_OBO_QUAL = re.compile(r"\{\s*" + _OBO_PAIR + r"(?:\s*,\s*" + _OBO_PAIR + r")*\s*\}")
_OBO_OPEN = re.compile(r"\{\s*" + _OBO_KEY)
_OBO_LOST = "\0"      # the comment of a line this reader gave up on


def _obo_parts(value, tag):
    # -> the field and its comment, both without a qualifier {key="value"}, which
    # older files also put after the comment. Other braces are part of the text. A
    # qualifier that cannot be read leaves nothing that can be trusted: _OBO_LOST.
    bang, end, quoted, i = None, len(value), False, 0
    while i < len(value):
        ch = value[i]
        if ch == "\\":
            i += 1
        elif ch == '"' and bang is None:
            quoted = not quoted
        elif ch == "{" and not quoted and _OBO_OPEN.match(value, i):
            m = _OBO_QUAL.match(value, i)
            rest = value[m.end():].lstrip() if m else "x"
            if rest and (bang is not None or not rest.startswith("!")):
                return "", _OBO_LOST
            if bang is not None:
                break
            end, i = i, m.end()
            continue
        elif ch == "!" and not quoted and bang is None:
            # older names such as "Glint! bloom"
            if not (tag == "name" and i and not value[i-1].isspace()):
                bang, end = i, min(end, i)
        i += 1
    comment = ""
    if bang is not None and value[bang+1:bang+2].isspace():
        comment = value[bang+1:i].strip()
    return value[:end].strip(), comment


def _obo_stanzas(text):
    kind, fields = "", []
    start = 0
    continued = False
    for number, line in enumerate(text.splitlines(True), 1):
        field = line.strip()
        tail = continued
        continued = (len(field) - len(field.rstrip("\\"))) % 2 == 1
        if tail:
            start += len(line)
            continue
        if field.startswith("["):
            yield kind, fields
            kind, fields = field.partition("!")[0].strip(), []
        elif field and not field.startswith(("!", "#", "//")):
            tag, _, body = line.partition(":")
            tag = tag.strip()
            if tag not in ("id", "name") and re.match(RS_CURIE_RE + r"(?=\s*[!{])", field):
                tag, body = "", line  # standalone ID ! label
            value = body.lstrip()
            off = start + len(line) - len(value)
            # Keep the field (including a name that suppresses id fallback)
            # but never use a fragment of a continued value.
            value, comment = ("", "") if continued else _obo_parts(value, tag)
            fields.append((tag, value, _obo_unescape(comment), number, off))
        start += len(line)
    yield kind, fields


def _obo_target(relation, target, comment, relations, terms):
    prefix = relations.get(relation)
    if relation in relations and prefix is None:
        return ""  # conflicting definitions
    if not prefix:
        if not re.fullmatch(r"[A-Za-z][\w-]*", relation):
            return ""
        prefix = relation.replace("_", " ")
    # Compare whole words, retaining the original spelling of the target.
    # A comment naming only the relation supplies no target label.
    words = prefix.split()
    parts = comment.split(None, len(words))
    if [w.casefold() for w in parts[:len(words)]] == [w.casefold() for w in words]:
        if (terms.get(target) or "").casefold() == comment.casefold():
            return comment
        return parts[-1] if len(parts) > len(words) else ""
    return comment if relations.get(relation) else ""


def extract_obo(text, rel, out):
    paired = set()
    relations, terms = {}, {}
    # Definitions can follow their uses. Never consult the validation map
    # to decide which part of a comment was written as the target label.
    for kind, fields in _obo_stanzas(text):
        if kind not in ("[Term]", "[Typedef]", "[Instance]"):
            continue
        ids = [f for f in fields if f[0] == "id"]
        names = [_obo_unescape(f[1]) for f in fields if f[0] == "name"]
        if len(ids) != 1 or len(names) > 1:
            continue
        _, ident, fallback, number, off = ids[0]
        if names:
            index = relations if kind == "[Typedef]" else terms
            if index.setdefault(ident, names[0]) != names[0]:
                index[ident] = None
        if _SC_FULL.fullmatch(ident):
            _explicit(out, paired, rel, number, off, ident, names[0] if names else fallback,
                      None if names else "begin")

    for _, fields in _obo_stanzas(text):
        for tag, value, comment, number, off in fields:
            if comment == _OBO_LOST:
                eol = text.find("\n", off)
                line = text[off:eol if eol >= 0 else len(text)]
                spots = [(f[4], f[4] + len(f[1])) for f in fields if f[0] == "id"] if tag == "name" else \
                        [(off, off + line.index("{"))] if "!" in line else []
                for at, stop in spots:
                    for spot, _, c in _ids_in(text, at, stop, False, broad=True):
                        if spot in paired:  # two broken names can refer to the same id line
                            continue
                        UNREAD_PAIRS.append((c, " ".join(line.split())[:60], rel, number))
                        paired.add(spot)
                continue
            # Only term references carry target names. Header fields, alias
            # IDs, metadata and extension tags can all have arbitrary comments.
            if not comment or tag not in ("", "is_a", "instance_of", "relationship",
                                          "intersection_of", "disjoint_from", "union_of",
                                          "equivalent_to", "replaced_by", "consider", "inverse_of",
                                          "transitive_over", "holds_over_chain", "domain", "range"):
                continue
            parts = value.split()
            if tag in ("relationship", "intersection_of") and len(parts) == 2:
                relation, target = parts
                comment = _obo_target(relation, target, comment, relations, terms)
            elif len(parts) == 1 and tag != "relationship":
                target = parts[0]
            else:
                continue
            if _SC_FULL.fullmatch(target):
                _explicit(out, paired, rel, number, off + len(value) - len(target), target, comment, "begin")
    _data_account(text, rel, paired, "obo")


# ── Python, Java and Kotlin ────────────────────────────────────────────────
class _Code:
    """A constant is (decoded text or None, source offset). Keep the offset
    even for computed labels, so an unread pair has a useful diagnostic."""
    def __init__(self, text, rel, out):
        self.text, self.rel, self.out = text, rel, out
        self.line = _line_finder(text)
        self.literals = {}
        self.opaque_strings = {}
        self.block_starts = {}
        self.paired = set()

    def literal(self, start, end, value):
        self.literals[start] = end, value
        return value, start

    def join(self, parts):
        value = "".join(s for s, _ in parts)
        pos = parts[0][1]
        # Keep intervening comments visible to the accounting pass.
        if len(parts) > 1 and re.fullmatch(CURIE_RE, _trim(value)):
            for _, off in parts:
                if off not in self.literals:
                    continue
                self.literals[off] = self.literals[off][0], value if off == pos else None
        return value, pos

    def pair(self, identifier, label, name=None):
        ident, pos = identifier
        ident = None if ident is None else _trim(ident)
        if ident is None or not re.fullmatch(CURIE_RE, ident) or pos in self.paired:
            return
        self.paired.add(pos)
        curie = ident.replace("_", ":")
        value, where = label
        if value is None:
            raw = ("<non-string label>" if where is None else
                   self.text[where:where + 200].partition("\n")[0])
            UNREAD_PAIRS.append((curie, raw, self.rel, self.line(pos)))
        else:
            if name and name.strip() and RE_CATEGORY.fullmatch(value.strip()):
                value = name
                LABEL_DEFERRED[0] += 1
            self.out.append((curie, value.strip(), self.rel, self.line(pos)))

    def call(self, name, identifier, label, strings):
        # Only computed arguments need evidence that a label was intended.
        if label[0] is not None or (_SC_TERM_CALL.search(name) and any(
                s is None or (s.strip() and not re.fullmatch(CURIE_RE, _trim(s)))
                for s in strings)):
            self.pair(identifier, label)

    def fields(self, items):
        fields = {}
        for key, value in items:
            if key is None or (key in ("id", "label") and key in fields):
                return  # computed key, malformed setter or ambiguous pair
            # Like json.loads, use the last written name.
            if key in ("id", "label", "name"):
                fields[key] = value
        if "id" in fields and "label" in fields:
            self.pair(fields["id"], fields["label"], fields.get("name", (None,))[0])

    def source_lines(self, pos, end, value):
        """Map lines in one decoded literal back to physical source lines."""
        pos = self.block_starts.get(pos, pos)
        first = self.line(pos)
        last = self.line(end - 1)
        size = len(value.splitlines())
        if first == last:
            return [first] * size
        raw = self.text[pos:end]
        if value.count("\n") != last - first or "\\\n" in raw:
            # An escaped newline starts another logical line on the same
            # physical line. A backslash continuation does the converse.
            numbers = [first]
            number = first
            for m in re.finditer(r"\\(?:u+000[aA]|x0[aA]|012|.)|\n", raw, re.S):
                if m[0] == "\n":
                    number += 1
                    numbers.append(number)
                elif m[0] == "\\\n":
                    number += 1
                elif m[0] == "\\n" or len(m[0]) > 2:
                    numbers.append(number)
            if len(numbers) >= size:
                return numbers
        return [min(first + i, last) for i in range(size)]

    def account(self):
        embedded = {}
        if not self.rel.lower().endswith(".json"):
            # The structured reader owns each identifier it paired. For the
            # rest, require two complete quoted tokens. Examples inside one
            # string or comment are handled separately below.
            for pos, ident, where, label in _one_calls(self.text, self.rel):
                if pos in self.paired or pos not in self.literals:
                    continue
                # An interpolated label has separately counted pieces. Use
                # its original spelling only for a complete legacy match.
                end, value = self.literals.get(where, (self.opaque_strings.get(where), label))
                if self.literals[pos][0] == pos + len(ident) + 2 and end == where + len(label) + 2:
                    self.pair((ident, pos), (value, where))
            for pos, (end, value) in self.literals.items():
                if pos in self.paired or not value or ("(" not in value and "id" not in value):
                    continue
                lines = self.source_lines(pos, end, value)
                embedded[pos] = _line_pairs(value, self.rel, self.out, source_lines=lines)
        _code_account(self.text, self.rel, self.paired, self.literals, embedded)


def extract_python(text, rel, out):
    import ast, io, tokenize

    try:
        tree = ast.parse(text)
    except (SyntaxError, ValueError, RecursionError) as error:
        RS_LEX_WARN.append(f"{rel}:{getattr(error, 'lineno', 1)}: cannot parse Python, using line patterns")
        return False

    code = _Code(text, rel, out)
    # AST columns are UTF-8 byte offsets. Only non-ASCII lines need a map.
    starts, columns, offset = [], {}, 0
    for line in text.split("\n"):
        starts.append(offset)
        offset += len(line) + 1
        if not line.isascii():
            byte = 0
            col = columns[len(starts)] = {}
            for j, char in enumerate(line):
                col[byte] = j
                byte += len(char.encode())
            col[byte] = len(line)

    def at(n, col):
        return starts[n - 1] + (columns[n][col] if n in columns else col)

    def position(node):
        return at(node.lineno, node.col_offset)

    # The AST folds adjacent strings, including any intervening comments.
    # Token columns count characters, so index their individual spans once.
    string_starts = []
    for tok in tokenize.generate_tokens(io.StringIO(text).readline):
        if tok.type not in (tokenize.STRING, tokenize.COMMENT, getattr(tokenize, "FSTRING_MIDDLE", -1)):
            continue
        start = starts[tok.start[0] - 1] + tok.start[1]
        end = starts[tok.end[0] - 1] + tok.end[1]
        value = tok.string
        if tok.type == tokenize.STRING:
            string_starts.append(start)
            try:
                decoded = ast.literal_eval(value)
                if isinstance(decoded, str):
                    value = decoded
            except (SyntaxError, ValueError):
                pass  # e.g. f-strings before 3.12: never evaluate interpolation
        code.literal(start, end, value)

    def literal(node):
        pos = position(node)
        end = at(node.end_lineno, node.end_col_offset)
        if pos not in code.literals:
            # A string in a pre-3.12 f-string expression.
            return node.value, pos
        if code.literals[pos][0] != end and re.fullmatch(CURIE_RE, _trim(node.value)):
            lo = bisect.bisect_left(string_starts, pos)
            hi = bisect.bisect_left(string_starts, end)
            for off in string_starts[lo:hi]:
                code.literals[off] = code.literals[off][0], node.value if off == pos else None
        return node.value, pos

    constants = {}

    def arg(node):
        return constants.get(node, (None, position(node)))

    # Work from the leaves up. Never run the program or evaluate an expression.
    nodes = list(ast.walk(tree))
    # On Python 3.9 the pieces of an f-string share its entire span.
    fragments = {v for n in nodes if isinstance(n, ast.JoinedStr) for v in n.values}
    for node in reversed(nodes):
        if isinstance(node, ast.Constant) and isinstance(node.value, str) and node not in fragments:
            constants[node] = literal(node)
        elif isinstance(node, ast.BinOp) and isinstance(node.op, ast.Add):
            if node.left in constants and node.right in constants:
                constants[node] = code.join([constants[node.left], constants[node.right]])
        elif isinstance(node, ast.Dict):
            # Unpacking and nonconstant keys supply no explicit field.
            code.fields((constants[k][0], arg(v))
                        for k, v in zip(node.keys, node.values) if k in constants)
        elif isinstance(node, ast.Call):
            if node.keywords:
                code.fields((kw.arg, arg(kw.value)) for kw in node.keywords)
            elif len(node.args) == 2:
                name = getattr(node.func, "attr", getattr(node.func, "id", ""))
                strings = (n.value if isinstance(n, ast.Constant) else None
                           for n in ast.walk(node.args[1])
                           if isinstance(n, ast.JoinedStr) or
                           (isinstance(n, ast.Constant) and isinstance(n.value, str)))
                code.call(name, *map(arg, node.args), strings)
        elif isinstance(node, ast.Tuple) and len(node.elts) == 2:
            # Keep the two-string data tuples read by the old line pattern.
            if all(v in constants for v in node.elts) and text[position(node)] == "(":
                code.pair(*map(arg, node.elts))

    code.account()
    return True


_JVM_ESCAPE = re.compile(r'\\(u+[0-9a-fA-F]{4}|[0-3][0-7]{2}|[0-7]{1,2}|.)', re.S)
_JVM_CHAR = {"n": "\n", "t": "\t", "b": "\b", "r": "\r", "f": "\f",
             "s": " ", "\n": "", '"': '"', "'": "'", "\\": "\\", "$": "$"}


def _jvm_string(body, block, kotlin):
    if block:
        if kotlin:
            return body
        # Java removes incidental indentation and trailing white space
        # before processing escapes. The closing delimiter sets a margin too.
        first, newline, body = body.partition("\n")
        if first.strip() or not newline:
            return None
        lines = body.split("\n")
        margin = min(len(s) - len(s.lstrip()) for i, s in enumerate(lines)
                     if s.strip() or i == len(lines) - 1)
        body = "\n".join(s[margin:].rstrip() for s in lines)

    def decode(m):
        esc = m[1]
        if esc.startswith("u"):
            return chr(int(esc[-4:], 16))
        if esc.isdigit() and not kotlin:
            return chr(int(esc, 8))
        return _JVM_CHAR[esc]

    try:
        value = _JVM_ESCAPE.sub(decode, body)
        if re.search(r"[\ud800-\udfff]", value):
            value = value.encode("utf-16", "surrogatepass").decode("utf-16")
        return value
    except (KeyError, ValueError):
        return None


# The value is a word, decoded literal or list of tokens inside a group.
_Token = namedtuple("_Token", "kind start end value")


def _jvm_lex(code, kotlin):
    """Group balanced delimiters as we go. A nested call is a single token
    in its parent. A Kotlin interpolation is opaque even when it has quotes."""
    text = code.text
    n = len(text)

    def quoted(i):
        start = i
        mark = '"""' if text.startswith('"""', i) else text[i]
        block = len(mark) == 3
        dynamic = False
        i += len(mark)
        piece = i
        while i < n:
            if text.startswith(mark, i):
                if block and kotlin:
                    while text.startswith('""""', i):
                        i += 1
                end = i + len(mark)
                if mark in ("'", '`'):
                    return _Token("other", start, end, None)
                value = None if dynamic else _jvm_string(text[start + len(mark):i], block, kotlin)
                if value is not None:
                    code.literal(start, end, value)
                    if block and not kotlin:
                        # Java removes the text block's opening newline.
                        code.block_starts[start] = text.index("\n", start, end) + 1
                else:
                    code.opaque_strings[start] = end
                    code.literal(piece, i, text[piece:i])
                return _Token("string", start, end, value)
            if text[i] == "\n" and not block:
                break
            if text[i] == "\\" and not (block and kotlin):
                i += 2
                continue
            if kotlin and mark.startswith('"') and text[i] == "$" and i + 1 < n:
                if text[i + 1] == "{":
                    dynamic = True
                    code.literal(piece, i, text[piece:i])
                    _, i = group(i + 1, "}")
                    piece = i
                    continue
                if text[i + 1].isidentifier():
                    dynamic = True
            i += 1
        raise ValueError(start, "unclosed quote")

    def group(start, close):
        tokens = []
        i = start + 1
        while i < n:
            ch = text[i]
            if ch.isspace():
                i += 1
                continue
            if text.startswith("//", i):
                end = text.find("\n", i)
                end = n if end < 0 else end
                code.literal(i, end, text[i + 2:end])
                i = end
                continue
            if text.startswith("/*", i):
                at, depth = i, 1
                i += 2
                piece = i
                while i < n and depth:
                    if kotlin and text.startswith("/*", i):
                        code.literal(piece, i, text[piece:i])
                        depth += 1
                        i += 2
                        piece = i
                    elif text.startswith("*/", i):
                        code.literal(piece, i, text[piece:i])
                        depth -= 1
                        i += 2
                        piece = i
                    else:
                        i += 1
                if depth:
                    raise ValueError(at, "unclosed comment")
                continue
            if ch in ")]}":
                if ch != close:
                    raise ValueError(i, "unexpected closing delimiter")
                return tokens, i + 1
            if ch in "([{":
                children, end = group(i, {"(": ")", "[": "]", "{": "}"}[ch])
                token = _Token(ch, i, end, children)
            elif ch in "'\"" or (kotlin and ch == '`'):
                token = quoted(i)
            else:
                word = _RS_IDENT.match(text, i)
                token = (_Token("word", i, word.end(), word[0]) if word else
                         _Token(ch, i, i + 1, ch))
            tokens.append(token)
            i = token.end
        if close:
            raise ValueError(start, "unclosed delimiter")
        return tokens, i

    return group(-1, None)[0]


def _jvm_args(tokens):
    args = [[]]
    for t in tokens:
        if t.kind == ",":
            args.append([])
        else:
            args[-1].append(t)
    if not args[-1]:
        args.pop()
    return args


def extract_jvm(text, rel, out):
    code = _Code(text, rel, out)
    kotlin = rel.lower().endswith(".kt")
    try:
        root = _jvm_lex(code, kotlin)
    except (ValueError, RecursionError) as error:
        off, reason = (error.args if isinstance(error, ValueError) else (0, "nesting too deep"))
        RS_LEX_WARN.append(f"{rel}:{code.line(off)}: {reason}, using line patterns")
        return False

    def arg(tokens):
        # Only literal (+ literal)*, with optional parentheses.
        parts = []
        for i, t in enumerate(tokens):
            if i % 2:
                if t.kind != "+":
                    break
            elif t.kind == "string" and t.value is not None:
                parts.append((t.value, t.start))
            elif t.kind == "(" and t.value:
                part = arg(t.value)
                if part[0] is None:
                    break
                parts.append(part)
            else:
                break
        else:
            if len(tokens) % 2:
                return code.join(parts)
        return None, tokens[0].start

    def strings(tokens):
        for t in tokens:
            if t.kind == "string":
                yield t.value
            elif t.kind in ("(", "[", "{"):
                yield from strings(t.value)

    def assignments(items):
        for item in items:
            if (len(item) >= 3 and item[0].kind == "word" and item[0].value in ("id", "label", "name")
                    and item[1].kind == "=" and item[2].kind != "="):
                yield item[0].value, arg(item[2:])

    def statements(tokens):
        row = []
        for t in tokens:
            if (row and "\n" in text[row[-1].end:t.start]
                    and row[-1].kind not in ("=", "+", ".") and t.kind not in ("+", ".", "?")):
                yield row
                row = []
            if t.kind == ";":
                yield row
                row = []
            else:
                row.append(t)
        yield row

    def callees(tokens):
        # A balanced <...> might just be two comparisons with calls
        # between them. Link each possible callee to its argument group
        # without hiding any tokens or rescanning nested type lists.
        angles, calls = [], {}
        for i, t in enumerate(tokens):
            if t.kind == "<":
                angles.append(i)
            elif t.kind == ">" and angles:
                left = angles.pop()
                if i + 1 < len(tokens) and tokens[i + 1].kind == "(":
                    if left and tokens[left - 1].kind == "word":
                        calls[left - 1] = i + 1
            elif t.kind in (";", "=", "{", "string"):
                angles.clear()
            elif t.kind == "(" and i and tokens[i - 1].kind == "word":
                calls[i - 1] = i
        return calls

    def setters(tokens, calls, i):
        # Consume only directly chained setters. A field access, a new
        # receiver, build() or even an unrecognised method ends the chain.
        fields = []
        while i in calls and re.fullmatch(r"set[A-Z]\w*", tokens[i].value):
            name = tokens[i].value
            if name in ("setId", "setLabel"):
                args = _jvm_args(tokens[calls[i]].value)
                if len(args) != 1 or not args[0]:
                    fields.append((None, None))
                else:
                    fields.append((name[3:].lower(), arg(args[0])))
            i = calls[i] + 1
            if i == len(tokens) or tokens[i].kind != ".":
                break
            i += 1
        code.fields(fields)
        return i - 1

    def visit(tokens, block=False):
        if kotlin and block:
            # A newline after an unbraced control statement need not
            # begin a sibling assignment. Do not join different branches.
            control = {"if", "else", "when", "while", "for", "do", "try", "catch", "finally"}
            rows = list(statements(tokens))
            if not any(row[0].kind == "word" and row[0].value in control for row in rows if row):
                code.fields(assignments(rows))
        for t in tokens:
            if t.kind in ("(", "[", "{"):
                visit(t.value, t.kind == "{")
        calls = callees(tokens)
        chain_end = -1
        for i, group in calls.items():
            name = tokens[i].value
            if i > chain_end and re.fullmatch(r"set[A-Z]\w*", name):
                chain_end = setters(tokens, calls, i)
            args = _jvm_args(tokens[group].value)
            if kotlin:
                code.fields(assignments(args))
            if len(args) == 2 and all(args):
                code.call(name, arg(args[0]), arg(args[1]), strings(args[1]))

    visit(root)
    code.account()
    return True


def _one_calls(text, rel):
    """Legacy calls with offsets at the opening quotes, like _Code.literal."""
    java = rel.lower().endswith(".java")

    def matches():
        if java:  # Java setters also span lines.
            for m in RE_SETIDLBL.finditer(text):
                yield 0, m
        start = 0
        for line in text.splitlines(True):
            for rx in ((RE_ONTCLASS,) if java else (RE_ONTCLASS, RE_SETIDLBL)):
                for m in rx.finditer(line):
                    yield start, m
            start += len(line)

    for base, m in matches():
        label = m[2].strip()
        if label and label not in ("label", "id", "type"):
            yield base + m.start(1) - 1, m[1], base + m.start(2) - 1, m[2]


def _line_pairs(text, rel, pairs, yaml_file=False, source_lines=None):
    """Run the legacy patterns on one file or one isolated piece of text.
    Return the identifier offsets in that same text for occurrence counts."""
    lines = text.splitlines()
    depths = _yaml_depths(lines, yaml_file, rel)
    # Where each line starts, so a pair can be accounted for by its offset.
    line_at, gen_off, _o = [], set(), 0
    for _l in text.splitlines(True):
        line_at.append(_o)
        _o += len(_l)
    carried = _yaml_carried(lines, depths, yaml_file) if yaml_file else None
    for pos, ident, _, label in _one_calls(text, rel):
        off = pos + 1 + len(ident) - len(_ltrim(ident))
        idx = bisect.bisect_right(line_at, off) - 1
        pairs.append((_trim(ident).replace("_", ":"), label.strip(), rel,
                      source_lines[idx] if source_lines else idx + 1))
        gen_off.add(off)
    for idx, line in enumerate(lines):
        number = source_lines[idx] if source_lines else idx + 1
        if yaml_file or rel.lower().endswith(".txt"):
            # A plain scalar may continue below a seemingly complete name.
            wraps = (yaml_file and "!" in line and _BANG.search(line)
                     and _yaml_continues(lines, idx, _yaml_key_col(line)[0], depths))
            if not wraps:
                _annotation(line, line_at[idx], number, rel, pairs, gen_off, yaml_file,
                            bool(carried and carried[idx]))
        mi = RE_YAML_ID.match(line)
        if mi:
            # Pair `id:` with a `label:` at the SAME indentation, within 3
            # peer lines, and stop at any other `id:` at that indent. Without the
            # indentation guard the scan walks out of its own mapping and
            # borrows a sibling block's label — e.g. in docs/evidence.rst it
            # paired `id: "PMID:30962759"` (whose sibling key is
            # `description:`, not `label:`) with the ECO label two lines up.
            found = _yaml_sibling(lines, idx, RE_YAML_LBL, yaml_file, depths)
            near = _yaml_sibling(lines, idx, RE_YAML_LBL, yaml_file, None)
            if near is not None and getattr(near, "raw", near) != getattr(found, "raw", found):
                # Mostly another mapping's label. But a layout the depth pass
                # misreads must never cost a label without a word.
                print(f"{rel}:{number}: the label nearest this id is not in its mapping, not used",
                      file=sys.stderr)
            if isinstance(found, str) and RE_CATEGORY.fullmatch(found):
                # Same rule as JSON: a category-shaped `label` beside a `name`
                # in the same mapping is a category; the name is checked.
                nm = _yaml_sibling(lines, idx, RE_YAML_NAME, yaml_file, depths)
                if isinstance(nm, Unread):
                    found = nm          # the name is the one to check
                elif nm:
                    found = nm
                    LABEL_DEFERRED[0] += 1
            if isinstance(found, Unread):
                # A label stands beside the id: it is a pair, one per place,
                # and it ends UNRESOLVED. Dropping it let a file end OK with
                # a wrong name in it.
                UNREAD_PAIRS.append((mi.group(1).replace("_", ":"), found.raw, rel, number))
                gen_off.add(line_at[idx] + mi.start(1))
            elif found:
                pairs.append((mi.group(1).replace("_", ":"), found, rel, number))
                gen_off.add(line_at[idx] + mi.start(1))
    return gen_off


def _extract_one(text, path, rel, pairs, id_tokens):
    """Read one file's text with the reader for its ending."""
    if os.environ.get("OTV_TEST_CRASH") == "file:" + os.path.basename(path):
        raise RuntimeError("test hook")      # test hook only: a crash inside one file
    for m in _ID_TOKEN_RE.finditer(text):
        id_tokens.add(m.group(1).replace("_", ":"))

    if path.lower().endswith(".obo"):
        extract_obo(text, rel, pairs)
        return
    if path.lower().endswith(".tsv"):
        extract_tsv(text, rel, pairs)
        return
    if path.lower().endswith(".json"):
        if extract_json(text, rel, pairs):
            return
        # The line patterns below still run and their pairs still count. But a
        # file this reader could not parse is not a file it read: with an
        # identifier in it, it is named, and the verdict cannot be OK.
        if _id_shaped(text):
            _not_read(rel, "JSON does not parse, read with the line patterns only")
    if path.lower().endswith(".py") and extract_python(text, rel, pairs):
        return
    if path.lower().endswith((".java", ".kt")) and extract_jvm(text, rel, pairs):
        return
    if path.lower().endswith(".rs"):
        # Rust gets ONLY the Rust extractors. The Java-shaped patterns below
        # accept underscore identifiers, which in Rust source are accessions.
        extract_rust(text, rel, pairs)
        return
    if path.lower().endswith(SCRIPT_EXTS):
        # Script gets ONLY the script reader, for the same reason: the line
        # patterns below take `id: 'user_1'` for an identifier.
        extract_script(text, rel, pairs)
        return

    yaml_file = _is_yaml(path)
    gen_off = _line_pairs(text, rel, pairs, yaml_file)
    if path.lower().endswith(MARKDOWN_EXTS):
        extract_markdown(text, rel, pairs, gen_off)
    if yaml_file:
        _yaml_account(text, rel, gen_off)
    elif path.lower().endswith(".txt"):
        _data_account(text, rel, gen_off, "txt")
    elif path.lower().endswith((".py", ".java", ".kt", ".json", ".proto", ".rst")):
        _code_account(text, rel, gen_off)


def extract(files):
    pairs = []          # (curie, label, relpath, lineno)
    id_tokens = set()   # every CURIE-shaped token seen, for the blind-spot count
    read = 0
    for rel, path in files:
        if not _is_regular(path):
            _not_read(rel, "not a regular file (a pipe, socket or device), not opened")
            continue
        try:
            with open(path, "rb") as fh:
                data = fh.read()
        except OSError:
            _not_read(rel)
            continue
        try:
            text, utf8 = _decode(data)
        except ValueError as error:
            _not_read(rel, str(error))
            continue
        text = text.replace("\r\n", "\n").replace("\r", "\n")     # as text mode reads it
        if not utf8 and _id_shaped(text):
            FILES_NOT_UTF8.append(rel)
        read += 1
        try:
            _extract_one(text, path, rel, pairs, id_tokens)
        except Exception as error:
            # One file's exception is that file's trouble. It is named with the class
            # of the exception (never the message, which can hold the file's text),
            # and the run goes on. What it found before it failed is kept.
            _not_read(rel, "exception: %s" % type(error).__name__)
            read -= 1

    # A pair that any other reader made as well (an ontologyClass call, an `id:` with
    # its `label:`) is a pair the version before read: it is judged as written, never
    # set aside, even when the same text also stands after `ID !` or before `[ID]`.
    made = {}
    for row in pairs:
        made[row[:3]] = made.get(row[:3], 0) + 1
    CERTAIN.update(k for k in UNCERT if made.get(k, 0) > EMITS.get(k, 0))

    # Dedup per (CURIE, label, FILE) — NOT per (CURIE, label). The same wrong
    # pair appearing in four files is four sites to fix, and issue #451 names
    # four affected locations; collapsing them to one would hide three of them.
    # A fifth field, used by the Rust extractor only: the literal on the OTHER
    # side of an identifier whose order is ambiguous. It is part of the key, so
    # an ambiguous occurrence and an unambiguous one never merge.
    dedup = {}
    for row in pairs:
        c, l, f, n = row[:4]
        alt = row[4] if len(row) > 4 else None
        key = (c, l, f, alt)
        prev = dedup.get(key)
        # Python visits the AST from the leaves up, then checks remaining
        # calls. Discovery order need not be source order.
        if prev is None or (n > 0 and (prev[3] == 0 or n < prev[3])):
            dedup[key] = (c, l, f, n, alt)
    return sorted(dedup.values(), key=lambda r: (r[0], r[1], r[2], r[3], r[4] or "")), id_tokens, read


# ── resolution ───────────────────────────────────────────────────────────────
_CACHE = {}          # CURIE -> (status, label, synonyms, detail)  — per-run cache
_LOOKUPS = [0]


def load_offline_map(path):
    m = {}
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            raw = raw.rstrip("\n")
            if not raw.strip() or raw.lstrip().startswith("#"):
                continue
            parts = raw.split("\t")
            curie = parts[0].strip()
            label = parts[1].strip() if len(parts) > 1 else ""
            syns = [s for s in (parts[2].split("|") if len(parts) > 2 else []) if s]
            # 4th column `obsolete` carries OLS4's is_obsolete flag, so the offline
            # path can reach the OBSOLETE status the live path reads from the API.
            retired = len(parts) > 3 and parts[3].strip().lower() == "obsolete"
            if label == "__NOTFOUND__":
                m[curie] = ("NOTFOUND", "", [], "term-not-found")
            elif label == "__ERROR__":
                m[curie] = ("ERROR", "", [], "simulated-lookup-failure")
            else:
                m[curie] = ("OBSOLETE" if retired else "FOUND", label, syns, "")
    return m


try:
    OFFLINE = load_offline_map(OFFLINE_MAP) if OFFLINE_MAP else None
except (OSError, ValueError) as e:
    sys.stderr.write("ontology-term-validate: cannot read --offline-map file: %s\n"
                     % (getattr(e, "strerror", None) or type(e).__name__))
    sys.exit(EXIT_USAGE)
MAP_PREFIXES = {c.partition(":")[0] for c in OFFLINE or ()}


def resolve(curie):
    if curie in _CACHE:
        return _CACHE[curie]
    res = _resolve_uncached(curie)
    _CACHE[curie] = res
    return res


def _resolve_uncached(curie):
    prefix = curie.split(":", 1)[0]
    if prefix.upper() not in PREFIX_ONTOLOGY and not (OFFLINE and curie in OFFLINE):
        return ("UNRESOLVED", "", [], "unknown-prefix:%s" % prefix)
    if OFFLINE is not None:
        hit = OFFLINE.get(curie)
        if hit is None:
            return ("UNRESOLVED", "", [], "not-in-offline-map")
        if hit[0] == "NOTFOUND":
            return ("UNRESOLVED", "", [], "term-not-found-in-ols4")
        if hit[0] == "ERROR":
            return ("UNRESOLVED", "", [], "simulated-lookup-failure")
        return (hit[0], hit[1], hit[2], "offline-map")
    if NO_NETWORK:
        return ("UNRESOLVED", "", [], "network-disabled")

    ont = PREFIX_ONTOLOGY[prefix.upper()] or prefix.lower()
    local = curie.split(":", 1)[1]
    lookup_curie = "%s:%s" % (CURIE_PREFIX_ALIAS.get(prefix.upper(), prefix), local)
    url = "%s/ontologies/%s/terms?obo_id=%s" % (
        OLS_BASE, ont, urllib.parse.quote(lookup_curie, safe=""))
    _LOOKUPS[0] += 1
    if _LOOKUPS[0] % 10 == 0:
        time.sleep(0.4)                       # be polite to a free public API
    try:
        req = urllib.request.Request(
            url, headers={"User-Agent": "ontology-term-validate/%s" % VERSION})
        with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
            body = json.load(r)
    except urllib.error.HTTPError as e:
        # 404 from OLS4 means "no such term", which is a determinate negative;
        # every other HTTP status is an indeterminate lookup failure. Both are
        # UNRESOLVED — they are only spelled differently so the reader can tell
        # a missing term from a broken service.
        if e.code == 404:
            return ("UNRESOLVED", "", [], "term-not-found-in-ols4")
        return ("UNRESOLVED", "", [], "lookup-failed:HTTP%s" % e.code)
    except Exception as e:
        return ("UNRESOLVED", "", [], "lookup-failed:%s" % type(e).__name__)
    try:
        terms = body.get("_embedded", {}).get("terms", [])
    except Exception:
        return ("UNRESOLVED", "", [], "unparseable-response")
    if not terms:
        return ("UNRESOLVED", "", [], "term-not-found-in-ols4")
    defining = [t for t in terms if t.get("is_defining_ontology")] or terms
    t = defining[0]
    lbl = t.get("label") or ""
    if not lbl:
        return ("UNRESOLVED", "", [], "term-has-no-label")
    syns = [s for s in (t.get("synonyms") or []) if isinstance(s, str)]
    return (("OBSOLETE" if t.get("is_obsolete") else "FOUND"), lbl, syns, ont)


# NOT AN IDENTIFIER SHAPE. (From review: gene symbols such as HGNC:CFTR have no
# digit but are real identifiers, and an all-capital prefix is how ontologies write
# them, so only an ALL-LOWERCASE prefix is set aside.) `enable:sort`, `pg:catalog`, `obo:id` are code, not
# ontology identifiers. A pair is set aside here ONLY when its prefix is not one
# we resolve, has no uppercase letter, AND its local part has no digit at all.
# Every other pair -- any
# known prefix (so `HP:abc` is still judged), any unknown prefix whose local part
# has a digit (`B:1`, `MeSH:D003920`), any capitalised prefix (`HGNC:CFTR`) -- goes on to be judged, and an unresolvable
# one is still UNRESOLVED. What is set aside is counted in the header and listed in the JSON,
# never folded into OK and never dropped without a word.
_NOT_SHAPE = []


def _not_id_shape(curie):
    pre, _, local = curie.partition(":")
    return (pre.upper() not in PREFIX_ONTOLOGY and not any(ch.isdigit() for ch in local)
            and pre == pre.lower())


# NOT A LABEL. Measured on twelve real projects: of 72 mismatches reported, 49
# were two strings side by side in test code where the second was never a
# name: ("CL:0000127", "cell_type"), ("HP:0001166", "HP:0040064"),
# ("CHEBI:6801", "MONDO:0005148"), ("CHEBI:1", "0.35"), or the identifier
# written again as its own label. None of these can be a wrong name, because
# none is a name. They are set aside, counted and listed.
#   - another identifier: colon form, or PREFIX_digits with a prefix this tool knows
#   - no letter in it at all
#   - the identifier itself again, whatever the punctuation
#   - the bare name of an ontology ("NCBITAXON"), one character ("P"), or a
#     bare field word from the list below ("name", "subject", "evidence"),
#     unless the ontology itself calls the term that (next point)
#   - a lower-case word_with_underscores, BUT ONLY when the identifier resolves
#     and its own label is not written that way. Sequence Ontology names are
#     all of that form (missense_variant), and so are the three Gene Ontology
#     roots. A first version set every such word aside and hid a wrong SO name;
#     review caught it. Now the ontology decides: if the term's label or a
#     synonym is itself word_with_underscores, the pair is judged.
# THE ONTOLOGY DECIDES. The last three kinds above, and the underscore kind,
# are set aside only when the term resolves and the text is NOT its label or
# one of its synonyms. Real terms are labelled "HP", "Uberon" and "evidence";
# written beside their own identifiers those are right and are judged OK.
# A FIELD WORD IS A SPECIAL CASE, found in review: NCIT has terms really
# called "Source" and "Subject", so "source" beside the identifier for Subject
# is a genuine swap. A field word is therefore set aside only when NO term of
# that ontology is labelled with it; if one is, or the ontology cannot be
# asked, the pair is judged.
# A single plain word that is not on the field list ("tissue" beside the id
# for lung) is NOT set aside: it may be a wrong name, and that is the thing
# this tool is for.
_NOT_LABEL = []
_SNAKE = re.compile(r"[a-z0-9]+(?:_[a-z0-9]+)+\Z")
_ID_COLON = re.compile(RS_CURIE_RE + r"\Z")
_ID_UNDER = re.compile(r"([A-Za-z]+)_[A-Za-z0-9]*\d[A-Za-z0-9]*\Z")
_KNOWN_SPELLED = set(PREFIX_ONTOLOGY) | set(CURIE_PREFIX_ALIAS.values())
_KNOWN_UPPER = {x.upper() for x in _KNOWN_SPELLED}
# Words that name a field, in test fixtures and canned replies. Measured: 50
# false mismatches in one Rust project were these beside an identifier.
_FIELD_WORDS = frozenset(("name", "label", "id", "type", "object", "subject", "predicate",
                          "category", "evidence", "value", "key", "description", "title",
                          "text", "source", "target", "xrefs", "synonyms"))


_CALLED = {}        # (ontology, word) -> True / False / None


def _some_term_is_called(curie, word):
    """Is ANY term of this identifier's ontology labelled exactly `word`?
    True, False, or None when it cannot be asked (no network, a failed lookup)."""
    prefix = curie.split(":", 1)[0].upper()
    if prefix not in PREFIX_ONTOLOGY:
        return None
    ont = PREFIX_ONTOLOGY[prefix] or prefix.lower()
    key = (ont, word.lower())
    if key in _CALLED:
        return _CALLED[key]
    if os.environ.get("OTV_TEST_SEARCH_FAILS") == "1":
        # Test hook only: the label search cannot be asked while term lookups
        # still answer. Nothing else can reach that state offline.
        ans = None
    elif OFFLINE is not None:
        ans = any(k.split(":", 1)[0].upper() == prefix and v[0] in ("FOUND", "OBSOLETE") and norm(v[1]) == norm(word)
                  for k, v in OFFLINE.items())
    elif NO_NETWORK:
        ans = None
    else:
        url = "%s/search?%s" % (OLS_BASE, urllib.parse.urlencode({
            "q": word, "ontology": ont, "exact": "true", "queryFields": "label",
            # A matching class from this ontology can fall beyond the first 20 hits.
            "rows": "20", "fieldList": "label,type,obo_id"}))
        _LOOKUPS[0] += 1
        if _LOOKUPS[0] % 10 == 0:
            time.sleep(0.4)
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "ontology-term-validate/%s" % VERSION})
            with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
                docs = json.load(r)["response"]["docs"]
            # Only a CLASS counts. Most ontologies import annotation properties
            # called label, id, type, title, description and source; a word that
            # only names a property cannot be the wrong name of a term.
            # ... and only one of the ontology's OWN terms: MONDO imports a
            # class called "object" from an upper ontology, which is not a disease.
            own = CURIE_PREFIX_ALIAS.get(prefix, prefix).upper() + ":"
            ans = any(d.get("type") == "class" and (d.get("obo_id") or "").upper().startswith(own)
                      and norm(d.get("label") or "") == norm(word) for d in docs)
        except Exception:
            ans = None
    _CALLED[key] = ans
    return ans


def _ontology_says(curie, s):
    """-> True the term resolves and s is its label or a synonym; False it
    resolves and s is neither; None it cannot be looked up."""
    status, cur, syns, _d = resolve(curie)
    if status == "UNRESOLVED":
        return None
    return any(norm(x) == norm(s) for x in [cur] + list(syns) if x)


def _not_a_label(curie, s):
    s = (s or "").strip()
    if _ID_COLON.match(s):
        return "another identifier"
    m = _ID_UNDER.match(s)
    if m and m.group(1) in _KNOWN_SPELLED:
        return "another identifier"
    if not re.search(r"[^\W\d_]", s):
        return "no letters"
    if norm(s) in (norm(curie), norm(curie.partition(":")[2])):
        return "the identifier again"
    kind = None
    if s.lower() in _FIELD_WORDS and s == s.lower() and _some_term_is_called(curie, s) is not False:
        # The ontology has a term really called this ("source", "subject" in
        # NCIT), or it could not be asked. Then the word may be a wrong NAME,
        # a swap of two real terms, and that is judged, never set aside.
        return None
    if s.upper() in _KNOWN_UPPER:
        kind = "an ontology's name"
    elif len(s) == 1:
        kind = "one character"
    elif s.lower() in _FIELD_WORDS and s == s.lower():
        kind = "a field name"
    elif _SNAKE.match(s):
        # Judge it when the ontology writes ITS label that way (Sequence
        # Ontology, the Gene Ontology roots): then a wrong one is a wrong name.
        status, cur, _syns, _d = resolve(curie)
        if status == "UNRESOLVED" or _SNAKE.match(cur or ""):
            return None
        kind = "a code name"
    if kind and _ontology_says(curie, s) is False:
        return kind
    return None


LABEL_DAMAGED = "label-has-unreadable-characters"


def _judge(status, cur, syns, detail, normalize, written):
    if status == "UNRESOLVED":
        return "UNRESOLVED", detail
    if "\ufffd" in (written or ""):
        # A character was lost in reading (a Latin-1 file): what was written is not
        # known. That holds whatever the rest of the name looks like. U+FFFD is not
        # a letter, so the name would compare equal to the right one, and the check
        # stands before every comparison.
        return "UNRESOLVED", LABEL_DAMAGED
    if status == "OBSOLETE":
        # A retired term is read BEFORE the synonym branch, or a written name
        # that is one of its synonyms reads SYNONYM and hides the retirement.
        # OLS4 writes the label as "obsolete <name>"; the bare name, the label
        # and every synonym are all the retired term's own names. A name that
        # is none of them falls through and is judged (MISMATCH).
        # Gated on OLS4's is_obsolete flag: a label that merely begins
        # "obsolete " on a live term is a different name, and is judged.
        own = [cur] + list(syns)
        if re.match(r"obsolete\s", cur or "", re.I):
            own.append(cur[len("obsolete"):])
        if any(normalize(x) == normalize(written) for x in own if x):
            return "OBSOLETE", detail
    if normalize(cur) == normalize(written):
        return ("OBSOLETE" if status == "OBSOLETE" else "OK"), detail
    if any(normalize(s) == normalize(written) for s in syns):
        return "SYNONYM", "exact synonym of %r" % cur
    return "MISMATCH", detail


# ── main ─────────────────────────────────────────────────────────────────────
roots = sys.argv[1:]
files = iter_files(roots)
pairs, id_tokens, files_read = extract(files)
if os.environ.get("OTV_TEST_CRASH") == "main":
    raise RuntimeError("test hook")          # test hook only: a crash outside any one file

_kept = []
for _p in pairs:
    if _not_id_shape(_p[0]):
        _NOT_SHAPE.append(_p)
        continue
    _alt = _p[4] if len(_p) > 4 else None
    _why = None if _p[:3] in EXPLICIT else _not_a_label(_p[0], _p[1])
    if _why and _alt is not None and not _not_a_label(_p[0], _alt):
        # a label sat on both sides and only one of them is a name: judge that one
        _p, _why = (_p[0], _alt, _p[2], _p[3], None), None
    elif not _why and _alt is not None and _not_a_label(_p[0], _alt):
        _p = (_p[0], _p[1], _p[2], _p[3], None)
    if _why:
        _NOT_LABEL.append((_p[0], _p[1], _p[2], _p[3], _why))
    else:
        _kept.append(_p)
pairs = _kept


def _start_json():
    return [{"curie": p[0], "written": p[1], "ontology": p[4], "file": p[2], "line": p[3]}
            for p in _NOT_START]


def _fold(text):
    return " ".join(unicodedata.normalize("NFC", text or "").casefold().split())


def _apart(ch):
    """A character that stands between a name and the text around it. A letter, a
    digit, and a hyphen or underscore joined straight to the name (`non-soil`,
    `cell-wall`) are part of one word."""
    return not ch.isalnum() and ch not in "-_"


def _start_unclear(written, cur, syns, mode):
    """The written text is not the name, but it ENDS with the term's own current
    name or an exact synonym ("end": `name [ID]`, where the text may begin before
    the name) or BEGINS with one ("begin": `ID ! name`, where it may go on after),
    at a word boundary. Then where the name starts is not certain, and a
    MISMATCH would be a guess."""
    w = _fold(written)
    names = [cur] + list(syns)
    if re.match(r"obsolete\s", cur or "", re.I):
        names.append(cur[len("obsolete"):])
    for name in names:
        n = _fold(name)
        if not n or len(w) <= len(n) or not any(ch.isalnum() for ch in n):
            continue
        if mode == "end" and w.endswith(n) and _apart(w[-len(n) - 1]):
            return True
        if mode == "begin" and w.startswith(n) and _apart(w[len(n)]):
            return True
    return False


# START OF THE NAME NOT CERTAIN. A pair read from `name [ID]` or `ID ! name` whose
# written text is not the term's name, but ends with it (or begins with it) at a
# word boundary, may be a name inside a sentence or a name with a note. It is set
# aside, counted, listed, and never counted OK. Pairs a reader is sure of, and
# pairs another reader made, are judged as before.
_NOT_START = []
_kept = []
for _p in pairs:
    _key = _p[:3]
    if _key in UNCERT and _key not in CERTAIN:
        _st, _cur, _syns, _det = resolve(_p[0])
        if (_st in ("FOUND", "OBSOLETE")
                and _judge(_st, _cur, _syns, _det, _explicit_norm, _p[1])[0] == "MISMATCH"):
            # Deduplication may have merged a bracket and a bang. Only
            # the side that can run into prose gets the allowance.
            held, clear = [], []
            for mode, number in UNCERT[_key].items():
                if _start_unclear(_p[1], _cur, _syns, mode):
                    held.append(number)
                else:
                    clear.append(number)
            if held:
                _NOT_START.append((*_key, min(held), _cur))
                if not clear:
                    continue
                _p = (*_key, min(clear), _p[4])
    _kept.append(_p)
pairs = _kept
_unread = [p for p in UNREAD_PAIRS if not _not_id_shape(p[0])]
_NOT_SHAPE.extend(p for p in UNREAD_PAIRS if _not_id_shape(p[0]))

src = ("offline-map" if OFFLINE is not None
       else ("disabled(--no-network)" if NO_NETWORK else OLS_BASE))
print("ontology-term-validate %s" % VERSION)
print("scan roots     : %d" % len(roots))
print("files read     : %d" % files_read)
if FILES_NOT_READ:
    print("files NOT read : %d — CANNOT-DETERMINE" % len(FILES_NOT_READ))
    for path in FILES_NOT_READ:
        print("    " + path + ("  (%s)" % FILES_NOT_READ_WHY[path] if path in FILES_NOT_READ_WHY else ""))
if FILES_NOT_UTF8:
    print("files not UTF-8: %d, read with replacement characters, holding an identifier-shaped token: %s%s"
          % (len(FILES_NOT_UTF8), ", ".join(sorted(FILES_NOT_UTF8)[:10]),
             "" if len(FILES_NOT_UTF8) <= 10 else ", ... %d more" % (len(FILES_NOT_UTF8) - 10)))
print("pairs found    : %d" % (len(pairs) + len(_unread)))
print("distinct CURIEs: %d" % len({p[0] for p in pairs} | {p[0] for p in _unread}))
print("resolver       : %s" % src)
_unl = len({o[3] for o in RS_OCC})
if _unl:
    print("unlabelled ids : %d distinct Rust identifier%s with no label beside %s — NOT checked%s"
          % (_unl, "" if _unl == 1 else "s", "it" if _unl == 1 else "them",
             "" if len(RS_OCC) == _unl else " [%d occurrences]" % len(RS_OCC)))
_unl = len({o[3] for o in SC_OCC})
if _unl:
    print("unlabelled ids : %d distinct identifier%s in script or Markdown with no label beside %s — NOT checked%s"
          % (_unl, "" if _unl == 1 else "s", "it" if _unl == 1 else "them",
             "" if len(SC_OCC) == _unl else " [%d occurrences]" % len(SC_OCC)))
_unl = len({o[3] for o in YAML_OCC})
if _unl:
    print("unlabelled ids : %d distinct identifier%s in YAML with no label beside %s — NOT checked%s"
          % (_unl, "" if _unl == 1 else "s", "it" if _unl == 1 else "them",
             "" if len(YAML_OCC) == _unl else " [%d occurrences]" % len(YAML_OCC)))
for ext, ids in DATA_OCC.items():
    if ids:
        print("unlabelled ids : %d distinct identifiers in %s — NOT checked [%d occurrences]"
              % (len(ids), ext.upper(), DATA_IDS[ext]["unchecked"]))
if LABEL_DEFERRED[0]:
    print("label deferred to name: %d (a category-shaped label sat beside a name; the name was checked, the label was not)"
          % LABEL_DEFERRED[0])
if SKIPPED_FILES:
    SKIPPED_FILES.sort()
    print("skipped files  : %d HTML, Vue or Svelte files NOT read" % len(SKIPPED_FILES))
    for path in SKIPPED_FILES[:10]:
        print("                 " + path)
    if len(SKIPPED_FILES) > 10:
        print("                 and %d more; --json lists them all" % (len(SKIPPED_FILES) - 10))
if SKIPPED_DIRS:
    print("skipped dirs   : %d director%s NOT read, holding files of a type this tool reads: %s%s"
          % (len(SKIPPED_DIRS), "y" if len(SKIPPED_DIRS) == 1 else "ies",
             ", ".join("%s (%d)" % d for d in SKIPPED_DIRS[:10]),
             "" if len(SKIPPED_DIRS) <= 10 else ", ... %d more" % (len(SKIPPED_DIRS) - 10)))
if LINKED_DIRS:
    print("linked dirs    : %d director%s NOT followed, holding files of a type this tool reads: %s%s"
          % (len(LINKED_DIRS), "y" if len(LINKED_DIRS) == 1 else "ies",
             ", ".join("%s (%d)" % d for d in LINKED_DIRS[:10]),
             "" if len(LINKED_DIRS) <= 10 else ", ... %d more" % (len(LINKED_DIRS) - 10)))
if _NOT_SHAPE:
    print("not id-shaped  : %d pair%s set aside -- lower-case unknown prefix and no digit in the local part (e.g. %s) -- NOT checked"
          % (len(_NOT_SHAPE), "" if len(_NOT_SHAPE) == 1 else "s",
             ", ".join(sorted({p[0] for p in _NOT_SHAPE})[:4])))
if _NOT_LABEL:
    print("not a label    : %d pair%s set aside -- the text beside the identifier is %s -- NOT checked"
          % (len(_NOT_LABEL), "" if len(_NOT_LABEL) == 1 else "s",
             ", ".join(sorted({p[4] for p in _NOT_LABEL}))))
if TSV_UNPROVEN:
    tables = {(t["file"], t["line"]): t["rows"] for t in TSV_UNPROVEN}
    total = sum(tables.values())
    print("tsv names      : %d table%s, %d row%s NOT checked for names — check for shifted columns"
          % (len(tables), "" if len(tables) == 1 else "s", total, "" if total == 1 else "s"))
    for t in TSV_UNPROVEN:
        print("    %(file)s:%(line)d  %(column)s column not proven: %(fit)d of %(resolved)d fit" % t)
if TSV_UNREAD:
    print("tsv rows       : %d row%s NOT read (ambiguous columns, cells or quotes) -- identifiers in %s, if any, are UNRESOLVED (row-not-read)"
          % (len(TSV_UNREAD), "" if len(TSV_UNREAD) == 1 else "s", "it" if len(TSV_UNREAD) == 1 else "them"))
if _NOT_START:
    print("start unclear  : %d pair%s set aside -- start of the name not certain (the text ends with or begins with the term's own name) -- NOT checked"
          % (len(_NOT_START), "" if len(_NOT_START) == 1 else "s"))
    for _p in _NOT_START[:20]:
        print("    %s:%d  %s  written %r, the term is %r" % (_p[2], _p[3], _p[0], _p[1], _p[4]))
    if len(_NOT_START) > 20:
        print("    ... and %d more (all of them are in --json)" % (len(_NOT_START) - 20))
if RS_LEX_WARN:
    print("lexer warnings : %d place%s where a reader lost its place -- pairs after %s may be missing:"
          % (len(RS_LEX_WARN), "" if len(RS_LEX_WARN) == 1 else "s", "it" if len(RS_LEX_WARN) == 1 else "each"))
    for w in RS_LEX_WARN:
        print("                 " + w)
print("")

if not pairs and not _unread and not FILES_NOT_READ:
    print("EMPTY SCAN — zero (CURIE, label) pairs were found%s." % (
        " to judge (%s)" % ", ".join(
            x for x in ("%d set aside as not identifier-shaped" % len(_NOT_SHAPE) if _NOT_SHAPE else "",
                        "%d set aside as not a label" % len(_NOT_LABEL) if _NOT_LABEL else "",
                        "%d set aside as start of the name not certain" % len(_NOT_START)
                        if _NOT_START else "") if x)
        if (_NOT_SHAPE or _NOT_LABEL or _NOT_START) else ""))
    print("This is UNKNOWABLE, not clean: an empty scan proves nothing about the")
    print("tree. Check the scan root, the file extensions, and the extractors.")
    print("")
    print("SUMMARY ok=0 synonym=0 mismatch=0 unresolved=0 obsolete=0 pairs=0")
    sys.stdout.flush()
    write_json({"version": VERSION, "verdict": "EMPTY-SCAN", "exit": EXIT_EMPTY, "pairs": [], "rows": [],
                "counts": {"ok": 0, "synonym": 0, "mismatch": 0,
                           "unresolved": 0, "obsolete": 0, "pairs": 0,
                           "not_identifier_shaped": len(_NOT_SHAPE), "not_a_label": len(_NOT_LABEL),
                           "start_not_certain": len(_NOT_START),
                           "label_deferred_to_name": LABEL_DEFERRED[0]},
                "start_not_certain_pairs": _start_json(),
                "tsv_name_columns_not_proven": TSV_UNPROVEN,
                "tsv_rows_not_read": [{"file": f, "line": l} for f, l in TSV_UNREAD],
                "lexer_warnings": RS_LEX_WARN, "files_not_read": FILES_NOT_READ,
                "files_not_read_reasons": FILES_NOT_READ_WHY, "files_not_utf8": sorted(FILES_NOT_UTF8),
                "skipped_files": SKIPPED_FILES,
                "skipped_dirs": [{"dir": d, "files": n} for d, n in SKIPPED_DIRS],
                "linked_dirs": [{"dir": d, "files": n} for d, n in LINKED_DIRS],
                "not_a_label_pairs": [
                    {"curie": p[0], "written": p[1], "file": p[2], "line": p[3], "why": p[4]} for p in _NOT_LABEL],
                "not_identifier_shaped_pairs": [
                    {"curie": p[0], "written": p[1], "file": p[2], "line": p[3]} for p in _NOT_SHAPE],
                **{ext + "_ids": counts for ext, counts in DATA_IDS.items()},
                "rust_ids": RS_IDS, "script_ids": SC_IDS, "yaml_ids": YAML_IDS}, indent=2)
    print("VERDICT EMPTY-SCAN (UNKNOWABLE) — exit %d" % EXIT_EMPTY)
    sys.exit(EXIT_EMPTY)

rows = []
for curie, label, rel, lineno, alt in pairs:
    previous = TSV_JUDGED.get((curie, label)) if rel.lower().endswith(".tsv") else None
    if previous:
        cur, verdict, note = previous
    else:
        answer = resolve(curie)
        cur = answer[1]
        normalize = _explicit_norm if (curie, label, rel) in EXPLICIT else norm
        verdict, note = _judge(*answer, normalize, label)
        if (verdict == "MISMATCH" or note == LABEL_DAMAGED) and alt is not None:
            # A label sat on BOTH sides of THIS occurrence. Order is not knowable
            # from syntax, so it passes if either one is the term's label. A label
            # that lost a character cannot be judged: the other one is, when it is whole.
            v2, n2 = _judge(*answer, normalize, alt)
            if n2 != LABEL_DAMAGED and (v2 != "MISMATCH" or note == LABEL_DAMAGED):
                label, verdict, note = alt, v2, n2
    rows.append({"curie": curie, "written": label, "ontology": cur,
                 "verdict": verdict, "note": note, "file": rel, "line": lineno})

for curie, raw, rel, lineno, *why in _unread:
    rows.append({"curie": curie, "written": raw, "ontology": "",
                 "verdict": "UNRESOLVED", "note": why[0] if why else "value-not-read",
                 "file": rel, "line": lineno})

rows.sort(key=lambda r: (r["verdict"], r["curie"], r["file"], r["line"]))
c = {k: 0 for k in ("OK", "SYNONYM", "MISMATCH", "UNRESOLVED", "OBSOLETE")}
for r in rows:
    c[r["verdict"]] += 1


def block(title, verdict, fmt):
    sel = [r for r in rows if r["verdict"] == verdict]
    if not sel:
        return
    print("%s (%d):" % (title, len(sel)))
    for r in sel:
        print(fmt(r))
        print("      at %s:%s" % (r["file"], r["line"] or "?"))
    print("")


block("MISMATCH — CURIE resolves to a DIFFERENT term than the label written",
      "MISMATCH",
      lambda r: '  %s  written=%r  ontology=%r' % (r["curie"], r["written"], r["ontology"]))
block("UNRESOLVED — CANNOT-DETERMINE (this is NOT a pass)", "UNRESOLVED",
      lambda r: '  %s  written=%r  reason=%s' % (r["curie"], r["written"], r["note"]))
block("OBSOLETE — label matches, but the term is deprecated (warning, non-gating)",
      "OBSOLETE",
      lambda r: '  %s  written=%r' % (r["curie"], r["written"]))

unknown_prefixes = sorted({t.split(":", 1)[0] for t in id_tokens
                           if t.split(":", 1)[0].upper() not in PREFIX_ONTOLOGY
                           and not (OFFLINE and t in OFFLINE)})
if unknown_prefixes:
    print("BLIND SPOT — CURIE-shaped tokens with prefixes this tool cannot resolve:")
    print("  %s" % ", ".join(unknown_prefixes[:40]))
    print("  (tokens of these prefixes that were paired with a label appear above")
    print("   as UNRESOLVED/unknown-prefix; unpaired ones were never checked)")
    print("")

print("SUMMARY ok=%d synonym=%d mismatch=%d unresolved=%d obsolete=%d pairs=%d"
      % (c["OK"], c["SYNONYM"], c["MISMATCH"], c["UNRESOLVED"], c["OBSOLETE"], len(rows)))

if c["MISMATCH"]:
    code, verdict = EXIT_MISMATCH, "MISMATCH"
elif c["UNRESOLVED"] or FILES_NOT_READ:
    # Tolerance covers a lookup that did not answer and a prefix nobody can look up.
    # An identifier the service says does not exist is an answer, and a bad one.
    # Neither does it cover a label with characters nobody could read.
    _absent = any(r["verdict"] == "UNRESOLVED" and r["note"] in ("term-not-found-in-ols4", LABEL_DAMAGED) for r in rows)
    if TOLERATE and not _unread and not FILES_NOT_READ and not _absent:
        code, verdict = EXIT_OK, "OK-WITH-UNRESOLVED (--tolerate-unresolved)"
    else:
        code, verdict = EXIT_UNRESOLVED, "CANNOT-DETERMINE"
else:
    code, verdict = EXIT_OK, "OK"
sys.stdout.flush()
write_json({"version": VERSION, "verdict": verdict, "exit": code,
            "resolver": src,
            "counts": {"ok": c["OK"], "synonym": c["SYNONYM"],
                       "mismatch": c["MISMATCH"],
                       "unresolved": c["UNRESOLVED"],
                       "obsolete": c["OBSOLETE"], "pairs": len(rows),
                       "not_identifier_shaped": len(_NOT_SHAPE), "not_a_label": len(_NOT_LABEL),
                           "start_not_certain": len(_NOT_START),
                           "label_deferred_to_name": LABEL_DEFERRED[0]},
            "start_not_certain_pairs": _start_json(),
            "tsv_name_columns_not_proven": TSV_UNPROVEN,
            "tsv_rows_not_read": [{"file": f, "line": l} for f, l in TSV_UNREAD],
            "lexer_warnings": RS_LEX_WARN, "files_not_read": FILES_NOT_READ,
                "files_not_read_reasons": FILES_NOT_READ_WHY, "files_not_utf8": sorted(FILES_NOT_UTF8),
            "skipped_files": SKIPPED_FILES,
            "skipped_dirs": [{"dir": d, "files": n} for d, n in SKIPPED_DIRS],
                "linked_dirs": [{"dir": d, "files": n} for d, n in LINKED_DIRS],
            "not_a_label_pairs": [
                {"curie": p[0], "written": p[1], "file": p[2], "line": p[3], "why": p[4]} for p in _NOT_LABEL],
            "not_identifier_shaped_pairs": [
                {"curie": p[0], "written": p[1], "file": p[2], "line": p[3]} for p in _NOT_SHAPE],
            **{ext + "_ids": counts for ext, counts in DATA_IDS.items()},
            "rust_ids": RS_IDS, "script_ids": SC_IDS, "yaml_ids": YAML_IDS,
            "rows": rows}, indent=2, sort_keys=True)
print("VERDICT %s — exit %d" % (verdict, code))
sys.exit(code)
PY
