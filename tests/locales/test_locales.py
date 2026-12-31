"""Every UI string has a translation in every locale file, and no Chinese is left in the code.
Run: python3 -m unittest discover -s tests/locales"""
import glob, json, os, re, unittest
R = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
CJK = re.compile(r"[\u4e00-\u9fff]")
PARTS = {
    "shell": ("tr", ["apple/Sources"], "apple/Sources/DeckCore/Resources/locales"),
    "host": ("ht", ["host/Sources"], "host/locales"),
}


def read(f):
    with open(f, encoding="utf-8") as h:
        return h.read()


def swift(dirs):
    for d in dirs:
        for f in sorted(glob.glob(os.path.join(R, d, "**", "*.swift"), recursive=True)):
            text = "\n".join(re.sub(r"(^|\s)//.*$", "", l) for l in read(f).split("\n"))
            yield os.path.relpath(f, R), text


def used(part):
    fn, dirs, _ = PARTS[part]
    keys = set()
    for f, text in swift(dirs):
        for m in re.finditer(r"\b" + fn + r'\("((?:[^"\\]|\\.)*)"', text):
            keys.add(json.loads('"' + m.group(1) + '"'))
    if part == "host":
        for f in glob.glob(os.path.join(R, "panels", "*.json")):
            p = json.loads(read(f))
            keys.add(p["title"])
            keys.update(i["label"] for i in p["strip"] + p["deck"]["items"])
    return keys


def tables(part):
    return {f: json.loads(read(f)) for f in sorted(glob.glob(os.path.join(R, PARTS[part][2], "*.json")))}


# the same in every language
SAME = {"Esc", "Tab", "Git", "\u2303C", "\u2303D", "\u2303Z"}


class Locales(unittest.TestCase):
    def test_every_string_is_translated(self):
        for part in PARTS:
            keys = used(part)
            self.assertGreater(len(keys), 50, part)
            self.assertTrue(tables(part), part)
            for f, t in tables(part).items():
                self.assertIn("_name", t, f)
                self.assertEqual(sorted(keys - set(t) - SAME), [], f"missing in {f}")
                self.assertEqual(sorted(set(t) - keys - {"_name"}), [], f"not used any more, {f}")

    def test_placeholders_match(self):
        for part in PARTS:
            for f, t in tables(part).items():
                for k, v in t.items():
                    self.assertEqual(sorted(re.findall(r"\{\d\}", k)), sorted(re.findall(r"\{\d\}", v)) if k != "_name" else [], f"{f}: {k}")

    def test_both_parts_have_the_same_languages(self):
        self.assertEqual(*[[os.path.basename(f) for f in tables(p)] for p in PARTS])

    def test_no_chinese_in_code_or_panels(self):
        bad = [f"{f}: {l.strip()[:80]}" for f, text in swift(["apple/Sources", "host/Sources", "thor/Sources"]) for l in text.split("\n") if CJK.search(l)]
        bad += [f for f in glob.glob(os.path.join(R, "panels", "*.json")) if CJK.search(read(f))]
        self.assertEqual(bad, [])


if __name__ == "__main__":
    unittest.main()
