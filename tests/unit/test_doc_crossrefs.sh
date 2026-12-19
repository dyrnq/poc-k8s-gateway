#!/usr/bin/env bash
#
# tests/unit/test_doc_crossrefs.sh
#
# Offline unit test for the cross references between the docs and the
# manifests: which manifest deploys the object of a case, which doc
# explains it, and do the links actually resolve.
#
# The mapping has exactly one source: the "按用例查" table in
# docs/manifests.md. Everything else — the 「清单」 column of the matrix
# in README.md, the landing table at the top of every topic file — is a
# view of it, and this test checks the views against the source, never
# one view against another. Without it, renaming a manifest or
# renumbering a case silently breaks the correspondence between the two
# halves of the repository, and nobody notices until someone tries to
# follow a link.
#
#   bash tests/unit/test_doc_crossrefs.sh

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

python3 - "${REPO_ROOT}" <<'PY'
import os, re, sys
from collections import defaultdict

ROOT = sys.argv[1]
MANIFESTS = os.path.join(ROOT, "tests/e2e/gateway/manifests")
DOCS = os.path.join(ROOT, "docs")
YAML_RE = re.compile(r"[A-Za-z0-9_.-]+\.yaml")

problems = []

def ok(msg):
    print("  ok   " + msg)

def bad(msg):
    problems.append(msg)
    print("  FAIL " + msg)

def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()

def table(text, header):
    """The rows of the first markdown table whose header cell is `header`."""
    lines = text.split("\n")
    for i, line in enumerate(lines):
        if line.strip().startswith(header):
            rows, j = [], i + 1
            if j < len(lines) and re.match(r"^\|[\s:\-|]+\|$", lines[j].strip()):
                j += 1
            while j < len(lines) and lines[j].strip().startswith("|"):
                body = lines[j].strip()[1:-1]
                rows.append([c.strip() for c in body.split("|")])
                j += 1
            return rows
    return None

def section(text, title):
    """The body of the "## <title>" section."""
    m = re.search(r"^## " + re.escape(title) + r"\s*$", text, re.M)
    if not m:
        return ""
    rest = text[m.end():]
    n = re.search(r"^## ", rest, re.M)
    return rest[:n.start()] if n else rest

def expand(cell):
    """'T06–T14、T19' -> {6, 7, ..., 19}"""
    out = set()
    for part in re.split(r"[、,]", cell):
        part = part.strip()
        if not part:
            continue
        m = re.fullmatch(r"T(\d+)[–\-—]T(\d+)", part)
        if m:
            out.update(range(int(m.group(1)), int(m.group(2)) + 1))
        elif re.fullmatch(r"T\d+", part):
            out.add(int(part[1:]))
    return out

def num(case):
    """'T07' -> 7"""
    return int(case[1:])

def slug(title):
    # GitHub: lowercase, then DELETE everything outside [\w\- ], then
    # every space becomes one hyphen (spaces are not merged).
    return re.sub(r"[^\w\- ]", "", title.lower()).replace(" ", "-")

def anchors(path):
    out, seen = set(), defaultdict(int)
    for line in read(path).split("\n"):
        m = re.match(r"^#{1,6}\s+(.*?)\s*$", line)
        if m:
            s = slug(m.group(1))
            n = seen[s]
            seen[s] += 1
            out.add(s if n == 0 else "%s-%d" % (s, n))
    return out

# ---------------------------------------------------------------- sources

poc = {}
for line in read(os.path.join(ROOT, "tests/e2e/gateway/poc.sh")).split("\n"):
    m = re.match(r'\s*run_case "(T\d+) .*?"\s+(case_\w+)', line)
    if m:
        poc[m.group(1)] = m.group(2)

manifests_md = read(os.path.join(DOCS, "manifests.md"))

truth_rows = table(section(manifests_md, "按用例查"), "| 用例 | 主清单 |")
reverse_rows = table(section(manifests_md, "按清单查"), "| 清单文件 |")
if truth_rows is None or reverse_rows is None:
    bad("docs/manifests.md: 按用例查 / 按清单查 那两张表找不到")
    print()
    print("doc cross references: %d TEST(S) FAILED" % len(problems))
    sys.exit(1)

truth = {}
for r in truth_rows:
    if len(r) < 5:
        continue
    case = r[0]
    main = YAML_RE.findall(r[1])
    others = YAML_RE.findall(r[2])
    fn = re.findall(r"`(case_\w+)`", r[3])
    docs = re.findall(r"\]\(([^)]+)\)", r[4])
    docs = [d.split("#")[0].split("/")[-1] for d in docs]
    truth[case] = {"main": main[0] if main else None,
                   "others": others,
                   "fn": fn[0] if fn else None,
                   "docs": docs}

matrix_rows = table(read(os.path.join(ROOT, "README.md")), "| # | 用例 | 清单 |")
matrix = {}
for r in matrix_rows or []:
    if len(r) >= 4 and re.fullmatch(r"T\d+", r[0]):
        files = YAML_RE.findall(r[2])
        matrix[r[0]] = files[0] if files else None

topic_files = ["routing.md", "request.md", "gateway.md", "traffic.md", "health.md",
               "protocols.md", "extensions.md", "traffic-control.md", "operations.md"]
landing = {}
for name in topic_files:
    rows = table(read(os.path.join(DOCS, name)), "| 清单 | 用例 |")
    if rows is None:
        landing[name] = None
        continue
    got = {}
    for r in rows:
        if len(r) < 2:
            continue
        files = YAML_RE.findall(r[0])
        for c in expand(r[1]):
            got[c] = files[0] if files else None
    landing[name] = got

index_rows = table(read(os.path.join(DOCS, "README.md")), "| 文件 | 讲什么 | 覆盖的用例 |")
coverage = {}
for r in index_rows or []:
    if len(r) < 3:
        continue
    m = re.search(r"\(([^)]+)\)", r[0])
    if m:
        coverage[m.group(1).split("#")[0].split("/")[-1]] = r[2]

manifest_files = sorted(os.listdir(MANIFESTS))

# ------------------------------------------------------- 1. truth vs poc.sh

if set(truth) == set(poc):
    ok("真源表的 %d 条用例跟 poc.sh 的 run_case 对得上" % len(poc))
else:
    bad("真源表和 poc.sh 的用例集合不一样：多 %s，少 %s"
        % (sorted(set(truth) - set(poc)), sorted(set(poc) - set(truth))))

wrong = [c for c in sorted(set(truth) & set(poc)) if truth[c]["fn"] != poc[c]]
if wrong:
    bad("这些用例的「用例函数」跟 poc.sh 登记的不一样："
        + ", ".join("%s(%s != %s)" % (c, truth[c]["fn"], poc[c]) for c in wrong))
else:
    ok("每条用例的函数名跟 poc.sh 里登记的一样")

# ------------------------------------------------- 2. truth vs manifests/

missing = set()
for c, v in truth.items():
    for f in ([v["main"]] if v["main"] else []) + v["others"]:
        if f not in manifest_files:
            missing.add(f)
if missing:
    bad("真源表里提到了不存在的清单文件：%s" % ", ".join(sorted(missing)))
else:
    ok("真源表里提到的清单文件都存在")

dash = sorted(c for c, v in truth.items() if not v["main"])
if dash != ["T01", "T02"]:
    bad("没有主清单的用例应该是 T01、T02，实际是：%s" % ", ".join(dash))
else:
    ok("只有 T01、T02 没有主清单")

touched = set()
for v in truth.values():
    if v["main"]:
        touched.add(v["main"])
    touched.update(v["others"])
orphan = [f for f in manifest_files if f not in touched]
if orphan:
    bad("这些清单文件在真源表里一次都没出现（孤儿）：%s" % ", ".join(orphan))
else:
    ok("%d 个清单文件全都在真源表里出现过" % len(manifest_files))

# ------------------------------------------------------- 3. README matrix

if set(matrix) == set(truth):
    ok("README 的矩阵有 %d 行，用例跟真源表对得上" % len(matrix))
else:
    bad("README 矩阵的用例集合跟真源表不一样：多 %s，少 %s"
        % (sorted(set(matrix) - set(truth)), sorted(set(truth) - set(matrix))))

wrong = [c for c in sorted(set(matrix) & set(truth)) if matrix[c] != truth[c]["main"]]
if wrong:
    bad("README 矩阵里这些用例的「清单」列跟真源表不一样："
        + ", ".join("%s(%s != %s)" % (c, matrix[c], truth[c]["main"]) for c in wrong))
else:
    ok("README 矩阵的「清单」列每一行都跟真源表一致")

# -------------------------------------------------------- 4. landing tables

for name in topic_files:
    got = landing[name]
    if got is None:
        bad("docs/%s: 开头那张落点表找不到" % name)
        continue
    want = {num(c): v["main"] for c, v in truth.items() if name in v["docs"]}
    if set(got) != set(want):
        bad("docs/%s 的落点表跟真源表说的不是一回事：多 %s，少 %s"
            % (name, sorted(set(got) - set(want)), sorted(set(want) - set(got))))
        continue
    wrong = [c for c in sorted(want) if got[c] != want[c]]
    if wrong:
        bad("docs/%s 的落点表里这些用例的清单不对：%s"
            % (name, ", ".join("T%02d(%s != %s)" % (c, got[c], want[c]) for c in wrong)))
    else:
        ok("docs/%s 的落点表：%d 条用例，跟真源表一致" % (name, len(got)))

# ------------------------------------------------------- 5. the reverse table

if len(reverse_rows) == len(manifest_files):
    ok("反向表 %d 行，跟清单目录一样多" % len(reverse_rows))
else:
    bad("反向表 %d 行，清单目录里是 %d 个文件" % (len(reverse_rows), len(manifest_files)))

seen = set()
for r in reverse_rows:
    if len(r) < 4:
        continue
    files = YAML_RE.findall(r[0])
    if not files:
        continue
    f = files[0]
    seen.add(f)
    want_main = sorted(num(c) for c, v in truth.items() if v["main"] == f)
    got_main = sorted(expand(r[1]))
    if want_main != got_main:
        bad("反向表里 %s 的「主清单的用例」不对：%s != %s"
            % (f, got_main, ["T%02d" % n for n in want_main]))
    want_dep = sum(1 for v in truth.values() if f in v["others"])
    try:
        got_dep = int(r[2])
    except ValueError:
        got_dep = -1
    if want_dep != got_dep:
        bad("反向表里 %s 的「被当依赖的用例数」不对：%s != %s" % (f, got_dep, want_dep))
    # The doc column: the files that talk about the cases this manifest
    # is the main manifest of. A manifest nobody owns has none.
    want_doc = []
    for c in sorted(truth):
        if truth[c]["main"] == f:
            for d in truth[c]["docs"]:
                if d not in want_doc:
                    want_doc.append(d)
    got_doc = [d.split("#")[0].split("/")[-1] for d in re.findall(r"\]\(([^)]+)\)", r[3])]
    if got_doc != want_doc:
        bad("反向表里 %s 的「文档」列不对：%s != %s" % (f, got_doc, want_doc))
absent = [f for f in manifest_files if f not in seen]
if absent:
    bad("反向表里没有这些清单文件：%s" % ", ".join(absent))
else:
    ok("反向表覆盖了全部 %d 个清单文件，用例和依赖数都对得上" % len(manifest_files))

# ------------------------------------------------- 6. docs/README.md column

for name in topic_files:
    cell = coverage.get(name)
    if cell is None:
        bad("docs/README.md 的表里没有 %s 这一行" % name)
        continue
    want = {num(c) for c, v in truth.items() if name in v["docs"]}
    got = expand(cell)
    if want != got:
        bad("docs/README.md 里 %s 的「覆盖的用例」不对：多 %s，少 %s"
            % (name, sorted(got - want), sorted(want - got)))
if not any("覆盖的用例" in p for p in problems):
    ok("docs/README.md 的「覆盖的用例」每一行都跟真源表一致")

# ------------------------------------------------------ 7. links and anchors

LINK = re.compile(r"\]\(([^)\s]+)")
checked = 0
for rel in ["README.md"] + ["docs/" + n for n in sorted(os.listdir(DOCS)) if n.endswith(".md")]:
    path = os.path.join(ROOT, rel)
    for target in LINK.findall(read(path)):
        if target.startswith(("http://", "https://", "mailto:")):
            continue
        checked += 1
        f, _, frag = target.partition("#")
        dest = os.path.normpath(os.path.join(os.path.dirname(path), f)) if f else path
        if not os.path.exists(dest):
            bad("%s 里的链接指向不存在的文件：%s" % (rel, target))
            continue
        if frag and dest.endswith(".md"):
            if frag not in anchors(dest):
                bad("%s 里的链接 %s 指向的锚点在 %s 里找不到"
                    % (rel, target, os.path.relpath(dest, ROOT)))
if not any("锚点" in p or "链接" in p for p in problems):
    ok("%d 个相对链接都能解析，锚点也都对得上" % checked)

# ------------------------------------------------------------------ verdict

print()
if problems:
    print("doc cross references: %d TEST(S) FAILED" % len(problems))
    sys.exit(1)
print("doc cross references: ALL TESTS PASSED")
PY
