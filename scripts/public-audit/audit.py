#!/usr/bin/env python3
"""Read-only, local pre-publication audit for PaneCord."""

import collections
import hashlib
import json
import platform
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import traceback
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = "MateuszJuszczyk/PaneCord"
counts = collections.Counter()
locations = {}
findings = set()
stage = "setup"


def check(ok):
    if not ok:
        raise ValueError()


def run(*args, **kw):
    return subprocess.check_output(args, stderr=subprocess.DEVNULL, **kw)


def digest(data):
    return hashlib.sha256(data).hexdigest()


def scanner():
    installed = shutil.which("gitleaks")
    if installed:
        return installed
    version = "8.30.1"
    prefix = "gitleaks_" + version
    arch = {"arm64": "arm64", "aarch64": "arm64", "x86_64": "x64"}[platform.machine()]
    archive = f"{prefix}_{platform.system().lower()}_{arch}.tar.gz"
    url = f"https://github.com/gitleaks/gitleaks/releases/download/v{version}/"

    def download(name):
        return run("curl", "-q", "-fsSL", "--proto", "=https", url + name)

    sums = download(prefix + "_checksums.txt").decode().splitlines()
    data = download(archive)
    check([digest(data), archive] in [line.split() for line in sums])
    (tmp / archive).write_bytes(data)
    executable = tmp / "gitleaks"
    with tarfile.open(tmp / archive) as package:
        executable.write_bytes(package.extractfile("gitleaks").read())
    executable.chmod(0o700)
    return executable


patterns = {
    "home": rb"(?:(?-i:/Users/)|/home/|[A-Z]:\\Users\\)[\w.-]+",
    "thread": rb"(?:t3[\w+.-]*://|https?://[^\s/]+/(?:[^\s]*/)?threads?/|mcp:launch:|thread:\s*(?=[^\s)]{0,180}[a-f0-9]{8}-[a-f0-9-]{27}))[^\s)]+",
    "discord": rb"(?:discord(?:app)?\.com/(?:channels|api/webhooks)/[^\s)]+|discord\.gg/[\w-]+|(?<!\d)\d{17,20}(?!\d))",
    "conversation": rb"(?:\"(?:author|username)\"\s*:\s*\{?.{0,180}\"content\"|\[\d\d:\d\d\]\s+[^\n]{1,60}:|(?:rozmow|wiadomo|conversation|chat log).{0,35}(?:prawdziw|real|prywatn))",
    "account": rb"(?:\b(?:codex[_ -]?b[12]|b1 i b2|quota\w*|quoty|subskrypc[^\s,.]*|subscription\w*|chatgpt|hold_until|(?:chatgpt|claude|codex) (?:pro\b|max|plus)|(?:backup|secondary|alt) accounts?|zapasow\w* kont\w*|kont\w* zapasow\w*)\b|limit\w* .{0,25}(?:codex|claude|5h)|codex.{0,30}(?:limit|%))",
    "credential": rb"(?:\b(?:token|password|passwd|secret|api[_-]?key|authorization|has..o)[\"']?\s*[:=]\s*[\"']?[\w./+~-]{8,}|\bmfa\.[\w-]{30,}|[\w-]{23,30}\.[\w-]{6}\.[\w-]{25,}|-----BEGIN [^-]*PRIVATE KEY-----)",
    "email": rb"[\w.+-]{1,64}@[\w.-]+\.[a-z]{2,24}\b",
    "phone": rb"\+48[ -]?\d{3}[ -]?\d{3}[ -]?\d{3}\b",
}
rules = re.compile(
    b"|".join(b"(?P<" + k.encode() + b">" + v + b")" for k, v in patterns.items()),
    re.IGNORECASE,
)


def record(kind, location, data, line):
    fp = digest(kind.encode() + b"\0" + location.encode() + b"\0" + data)
    findings.add((fp, kind, location, line))


def scan(kind, location, data):
    counts[kind] += 1
    # Keep arbitrary bytes and also expose embedded wide strings to both scanners.
    if b"\0" in data:
        counts["binary"] += 1
        data += b"\n" + b"\n".join(
            m[0][::2] for m in re.finditer(rb"(?:[ -~]\x00){5,}", data)
        )
    name = str(len(locations))
    locations[name] = location
    (corpus / name).write_bytes(data)
    if b"\0" in data:
        # Gitleaks skips binary files. Give it a text projection as well.
        (corpus / (name + ".txt")).write_bytes(data.translate(BINARY_TEXT))


BINARY_TEXT = bytes(i if 32 <= i < 127 or i in (9, 10, 13) else 10 for i in range(256))


def custom():
    # Match raw bytes, including NULs, using ripgrep's PCRE2 engine.
    command = [
        "rg",
        "--no-config",
        "-a",
        "--no-unicode",
        "-i",
        "-P",
        "-o",
        "-n",
        "-H",
        "--no-heading",
        "--color=never",
        "-g",
        "!*.txt",
        rules.pattern.decode(),
        ".",
    ]
    result = subprocess.run(command, check=False, cwd=corpus, capture_output=True)
    check(result.returncode in (0, 1) and not result.stderr)
    seen = set()
    for row in result.stdout.split(b"\n"):
        if not row:
            continue
        file, line, value = row.split(b":", 2)
        location = locations[Path(file.decode()).name]
        category = rules.fullmatch(value).lastgroup
        if category == "email" and (
            value.endswith(b"@users.noreply.github.com")
            or digest(value + b"\n")
            == "b77093c606a97f122470cd2ff9c400b72c9f4edd434384c6fe50c45d8e0d4ab2"
        ):
            continue
        if (location, category, value) not in seen:
            record(category, location, value, int(line))
            seen.add((location, category, value))


def git_objects():
    repo = tmp / "git"
    run("git", "init", "--bare", "-q", repo)
    git = ["git", "-C", repo]
    run(
        *git,
        "fetch",
        "-q",
        "--no-tags",
        "https://github.com/" + REPO + ".git",
        *[f"+refs/{s}/*:refs/{s}/*" for s in ("heads", "tags", "pull")],
    )
    run(*git, "show-ref", "--verify", "refs/heads/main")
    refs = run(*git, "for-each-ref", "--format=%(refname)").splitlines()
    for ref in refs:
        scan(ref.split(b"/")[1].decode(), "ref-" + digest(ref)[:16], ref)
    ids = run(*git, "rev-list", "--objects", "--all", "--no-object-names")
    (tmp / "ids").write_bytes(ids)
    with (
        (tmp / "ids").open("rb") as source,
        subprocess.Popen(
            git + ["cat-file", "--batch"],
            stdin=source,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
        ) as process,
    ):
        for oid in ids.splitlines():
            actual, kind, size = process.stdout.readline().split()
            check(actual == oid)
            data = process.stdout.read(int(size))
            check(len(data) == int(size) and process.stdout.read(1) == b"\n")
            if kind == b"tree":
                names = []
                while data:
                    item, data = data.split(b"\0", 1)
                    names.append(item)
                    data = data[20:]
                data = b"\n".join(names)
            scan(kind.decode(), oid.decode(), data)
        check(process.wait() == 0)


def connection(parent, typename, field, fields):
    cursor = None
    seen = set()
    while True:
        query = f"""query($id:ID!, $after:String){{
          node(id:$id){{... on {typename} {{ {field}(first:100,after:$after){{
          totalCount pageInfo{{hasNextPage endCursor}} nodes{{id {fields}}} }}}}}}}}"""
        payload = {"query": query, "variables": {"id": parent, "after": cursor}}
        result = json.loads(
            run(
                "gh",
                "api",
                "graphql",
                "--input",
                "-",
                input=json.dumps(payload).encode(),
            )
        )
        check(not result.get("errors"))
        page = result["data"]["node"][field]
        for node in page["nodes"]:
            check(node["id"] not in seen)
            seen.add(node["id"])
            yield node
        info = page["pageInfo"]
        if not info["hasNextPage"]:
            check(len(seen) == page["totalCount"])
            return
        check(info["endCursor"] and page["nodes"] and info["endCursor"] != cursor)
        cursor = info["endCursor"]


def edits(node, child, loc):
    for edit in connection(node, child, "userContentEdits", "deletedAt diff"):
        if edit["deletedAt"]:
            counts["deletedEdits"] += 1
        else:
            scan("edits", loc + "/" + edit["id"], edit["diff"].encode())


def discussion(parent, typename, field, child, prefix=""):
    fields = "body userContentEdits(first:1){totalCount}"
    if child in ("Issue", "PullRequest"):
        fields += " number title comments {totalCount}"
    if child == "PullRequest":
        fields += " reviews {totalCount} reviewThreads {totalCount}"
    for item in connection(parent, typename, field, fields):
        loc = prefix + child + "-" + str(item.get("number", item["id"]))
        scan(child, loc, (item.get("title", "") + "\n" + item["body"]).encode())
        node = item["id"]
        if item["userContentEdits"]["totalCount"]:
            edits(node, child, loc)
        if child in ("Issue", "PullRequest") and item["comments"]["totalCount"]:
            discussion(node, child, "comments", "IssueComment", loc + "/")
        if child == "PullRequest" and item["reviews"]["totalCount"]:
            discussion(node, child, "reviews", "PullRequestReview", loc + "/")
        if child == "PullRequest" and item["reviewThreads"]["totalCount"]:
            for thread in connection(node, child, "reviewThreads", ""):
                discussion(
                    thread["id"],
                    "PullRequestReviewThread",
                    "comments",
                    "PullRequestReviewComment",
                    loc + "/",
                )


def pages(endpoint):
    seen = set()
    number = 1
    while True:
        page = json.loads(
            run(
                "gh", "api", "repos/" + REPO + endpoint + f"?per_page=100&page={number}"
            )
        )
        check(isinstance(page, list))
        if not page:
            return
        for item in page:
            check(item["id"] not in seen)
            seen.add(item["id"])
            yield item
        number += 1


def releases():
    for release in pages("/releases"):
        loc = "release-" + str(release["id"])
        scan("releases", loc, json.dumps(release, ensure_ascii=False).encode())
        for asset in pages(f"/releases/{release['id']}/assets"):
            aid = str(asset["id"])
            data = run(
                "gh",
                "api",
                "-H",
                "Accept: application/octet-stream",
                "repos/" + REPO + "/releases/assets/" + aid,
            )
            check(len(data) == asset["size"])
            loc = "asset-" + aid
            scan("assets", loc, data)
            if (
                asset["name"]
                .lower()
                .endswith((".dmg", ".zip", ".tar.gz", ".tgz", ".tar"))
            ):
                path = tmp / "archive"
                path.write_bytes(data)
                listing = run("7zz", "l", "-slt", path)
                scan("listings", loc + "/listing", listing)
                scan("unpacked", loc + "/contents", run("7zz", "x", "-so", path))


def leaks(executable):
    report = tmp / "result.json"
    run(
        executable,
        "dir",
        "--redact=100",
        "--ignore-gitleaks-allow",
        "--exit-code=0",
        "--report-format=json",
        "--report-path",
        report,
        "--no-banner",
        corpus,
        cwd=tmp,
    )
    for result in json.loads(report.read_bytes()):
        name = Path(result["File"]).stem
        record(
            "gitleaks-" + result["RuleID"],
            locations[name],
            (corpus / name).read_bytes(),
            result["StartLine"],
        )


def groups(results):
    # Repeated matches across immutable Git revisions share one review.
    # Any addition or removal changes the fingerprint of the entire group.
    buckets = collections.defaultdict(list)
    for result in sorted(results):
        fp, kind, location, _ = result
        if re.fullmatch("[0-9a-f]{40}", location):
            buckets[kind, fp[0]].append(result)
        else:
            yield fp, [result]
    for group in buckets.values():
        yield digest("".join(row[0] for row in group).encode()), group


def main():
    global tmp, corpus, stage
    with tempfile.TemporaryDirectory() as work:
        tmp = Path(work)
        corpus = tmp / "corpus"
        corpus.mkdir()
        counts.update(
            dict.fromkeys(
                ["CommitComment", "PullRequestReview", "PullRequestReviewComment"], 0
            )
        )
        stage = "scanner"
        executable = scanner()
        stage = "git"
        git_objects()
        stage = "releases"
        releases()
        stage = "discussions"
        root = json.loads(run("gh", "api", "repos/" + REPO))["node_id"]
        discussion(root, "Repository", "issues", "Issue")
        discussion(root, "Repository", "pullRequests", "PullRequest")
        for comment in pages("/comments"):
            scan(
                "CommitComment",
                "commit-comment-" + str(comment["id"]),
                comment["body"].encode(),
            )
            edits(
                comment["node_id"],
                "CommitComment",
                "commit-comment-" + str(comment["id"]),
            )
        stage = "patterns"
        custom()
        stage = "gitleaks"
        leaks(executable)
        reviewed = {
            line.split()[0]
            for line in (HERE / "reviewed.txt").read_text().splitlines()
            if line
        }
        new = []
        for fingerprint, group in groups(findings):
            if fingerprint not in reviewed:
                new.extend(group)
                for finding in group:
                    print(*finding, fingerprint)
        print("new", len(new), "total", len(findings))
        return int(bool(new))


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:  # noqa: BLE001 - never echo sensitive exception text
        print(
            "Incomplete:",
            stage,
            type(error).__name__,
            [x.lineno for x in traceback.extract_tb(error.__traceback__)],
        )
        sys.exit(2)
    finally:
        print(dict(counts))
