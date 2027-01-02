"""Speakers follow their lines through edits. Model-free."""
from itertools import combinations
from pathlib import Path
import random, sys, time
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "engine"))
import narrator as n


def edit(before, after, voices, review=()):
    """Lines and {index: voice} in, {index: voice} and flagged indices out."""
    def keys(lines):
        return [(t, o) for t, _, o, _ in n.assigned_passages([(x, 0) for x in lines], [])]
    old, new = keys(before), keys(after)
    rules = [dict(text=old[i][0], occurrence=old[i][1], voice=v, variant=2) for i, v in voices.items()]
    flags = [dict(text=old[i][0], occurrence=old[i][1]) for i in review]
    result, flagged = n.rebase_voices([(x, 0) for x in before], [(x, 0) for x in after], rules, flags)
    for rule in result:
        kept = any(rule["text"] == old[i][0] and rule["voice"] == v for i, v in voices.items())
        assert rule["variant"] == (2 if kept else 0), rule
    return ({new.index((r["text"], r["occurrence"])): r["voice"] for r in result},
            [new.index((r["text"], r["occurrence"])) for r in flagged])


yes = ["Start.", "Yes.", "Middle.", "Yes.", "End."]
# The reported case. A repeated line is added above and the last line changes in the same edit.
assert edit(yes, ["Start.", "Yes.", "Yes.", "Middle.", "Yes.", "End!"], {3: "a"}) == ({4: "a"}, [])
assert edit(yes, ["Intro."] + yes, {3: "a"}) == ({4: "a"}, [])
assert edit(yes, yes[:3] + yes[4:], {3: "a"}) == ({}, [])
# Rewrites and moves.
assert edit(["One.", "Two."], ["One.", "Something else."], {1: "a"}) == ({1: "a"}, [])
assert edit(["One.", "Two.", "Three."], ["Three.", "One.", "Two."], {2: "a"}) == ({0: "a"}, [])
assert edit(["One.", "Two."], ["Two.", "One."], {0: "a"}) == ({1: "a"}, [])
# Both halves of a split keep the speaker, also with a small change or a new line nearby.
whole = "The door opened slowly. Nobody was there."
halves = ["The door opened slowly.", "Nobody was there."]
assert edit(["Intro.", whole, "End."], ["Intro.", *halves, "End."], {1: "a"}) == ({1: "a", 2: "a"}, [])
assert edit(["Intro.", whole], ["Intro.", halves[0], "Nobody was here."], {1: "a"}) == ({1: "a", 2: "a"}, [])
assert edit([whole, "End."], ["A new opening line.", *halves, "End."], {0: "a"}) == ({1: "a", 2: "a"}, [])
russian = "Дверь медленно открылась. Там никого не было."
assert edit([russian], ["Дверь медленно открылась.", "Там никого не было."], {0: "a"}) == ({0: "a", 1: "a"}, [])
# A merge is certain with one speaker and a guess with two.
assert edit(halves, [whole], {0: "a", 1: "a"}) == ({0: "a"}, [])
assert edit(halves, [whole], {0: "a"}) == ({0: "a"}, [0])
assert edit(halves, [whole], {0: "a", 1: "b"}) == ({0: "a"}, [0])
# Nothing shows which repeated line is new. The same edit without voices is silent.
assert edit(["Yes.", "Yes."], ["Yes."]*3, {1: "a"})[1] == [1, 2]
assert edit(["Yes.", "Yes."], ["Yes."], {1: "a"})[1] == [0]
assert edit(["Yes.", "Yes."], ["Yes."], {0: "a", 1: "a"}) == ({0: "a"}, [])
assert edit(["Yes.", "Yes."], ["Yes."]*3, {}) == ({}, [])

# Trusted edit spans disambiguate which identical passage survived a paste.
line = "A repeated line with an emoji 🐿 and cafe\u0301, long enough to remain a separate passage in the chapter."
middle = "A different middle paragraph that keeps the old occurrences distinguishable."
old = line + "\r\n\r\n" + middle + "\r\n\r\n" + line
at = old.rfind(line)
inserted = line + "\r\n\r\n"
new = old[:at] + inserted + old[at:]
before = [(line, 0), (middle, 0), (line, 0)]
after = [(line, 0), (middle, 0), (line, 0), (line, 0)]
rules = [dict(text=line, occurrence=1, voice="assigned", variant=2)]
spans = [[0, 0, at], [at, at + len(inserted), len(old) - at]]
kept, flags = n.rebase_voices(before, after, rules, before_text=old, after_text=new, kept=spans)
assert kept[0]["occurrence"] == 2 and flags == [], (kept, flags)
# The same final text can also result from appending: then the old assignment stays on occurrence 1.
appended = old + "\r\n\r\n" + line
assert appended == new
kept_after, flags_after = n.rebase_voices(before, after, rules, before_text=old, after_text=appended,
                                         kept=[[0, 0, len(old)]])
assert kept_after[0]["occurrence"] == 1 and flags_after == [], (kept_after, flags_after)
preserved, pending = n.rebase_voices(before, after, rules, [dict(text=line, occurrence=1)],
                                     before_text=old, after_text=new, kept=spans)
assert preserved[0]["occurrence"] == 2 and pending == [dict(text=line, occurrence=2)]
baseline = n.rebase_voices(before, after, rules)
for invalid in (None, [[0, 0, True]],
                [[0, 0, len(old) + 1]], [[0, 0, at], [at - 1, at, 1]], []):
    assert n.rebase_voices(before, after, rules, before_text=old, after_text=new, kept=invalid) == baseline
# Even a fully usable anchor must be discarded if any other hint is corrupt.
# Put a valid anchor before malformed tails so an early return would silently
# accept the wrong history. Prefix whitespace gives us 255 independent spans.
padding = " " * 256
prefix = [[i, i, 1] for i in range(256)]
anchor = [256, 256, len(old)]
def padded_rebase(hints):
    return n.rebase_voices(before, after, rules, before_text=padding + old,
                           after_text=padding + new, kept=hints)

assert padded_rebase(prefix[:255] + [anchor]) == (kept_after, flags_after)
assert padded_rebase(prefix + [anchor]) == baseline
assert padded_rebase([anchor]) != baseline
for tail in (None, {}, "bad", [0, 0], [0, 0, 0, 0], [0, 0, 1],
             [256 + len(old), 256 + len(old), 1]):
    assert padded_rebase([anchor, tail]) == baseline, tail
for field in range(3):
    for value in (False, True, None, "1", 1.0, {}, [], -1, 10**80):
        corrupt = [1, 1, 1]
        corrupt[field] = value
        assert padded_rebase([corrupt, anchor]) == baseline, corrupt
# A valid-looking offset that maps a space to a different character also
# invalidates a later, otherwise decisive anchor.
assert n.rebase_voices(before, after, rules, before_text=" " + old, after_text="\t" + new,
                       kept=[[0, 0, 1], [1, 1, len(old)]]) == baseline

# Every insertion position gives identical final text. Each original occurrence
# must keep its own reading metadata through paste and the inverse edit.
def check_repeated_paste(text, separator, count, position):
    original = separator.join([text] * count)
    changed = separator.join([text] * (count + 1))
    width = len(text) + len(separator)
    cut = min(len(original), position * width)
    spans = [[0, 0, cut]] if cut else []
    if cut < len(original):
        spans.append([cut, cut + width, len(original) - cut])
    atoms = [(text, 0)] * count
    expanded = atoms + [(text, 0)]
    original_rules = [dict(text=text, occurrence=i, voice=f"speaker-{i}", variant=i + 1,
                           count=i + 2, pin=i, last=i + 1) for i in range(count)]
    pending = [dict(text=text, occurrence=i) for i in range(0, count, 2)]
    def shifted(items):
        return [dict(r, occurrence=r["occurrence"] + int(r["occurrence"] >= position)) for r in items]
    pasted = n.rebase_voices(atoms, expanded, original_rules, pending,
                             before_text=original, after_text=changed, kept=spans)
    assert pasted == (shifted(original_rules), shifted(pending)), (count, position, pasted)
    undone = n.rebase_voices(expanded, atoms, *pasted, before_text=changed, after_text=original,
                             kept=[[b, a, length] for a, b, length in spans])
    assert undone == (original_rules, pending), (count, position, undone)


for separator in ("\n\n", "\r\n\r\n", " [[pause:0.5]] "):
    for count in range(1, 13):
        for position in range(count + 1):
            check_repeated_paste(line, separator, count, position)

# A marker inside a passage cannot accidentally become part of a trusted hint.
marker_old = "A first clause. [[pause:0.5]] A second clause."
marker_atoms = [("A first clause.", 0), ("A second clause.", 0)]
assert n._passage_ranges(marker_old, marker_atoms) == [(0, 15), (30, 46)]
# A voiced line replaced by two unrelated lines stays on one of them for review.
kept, flagged = edit(["One.", "Two.", "End."], ["One.", "Red fox.", "Blue sky.", "End."], {1: "a"})
assert list(kept.values()) == ["a"] and flagged == list(kept)
# An open question follows its line through later edits.
assert edit(["One.", "Two."], ["Zero.", "One.", "Two."], {1: "a"}, [1]) == ({2: "a"}, [2])
assert edit(["One.", "Two."], ["Zero.", "One.", "Two."], {}, [1]) == ({}, [2])
assert edit(["One."], [], {0: "a"}) == ({}, []) and edit([], ["One."], {}) == ({}, [])
# A missing voice is still an assignment.
assert edit(halves, [whole], {0: None}) == ({0: None}, [0])


def every_pairing(old, new):
    """All longest in-order pairings, by brute force."""
    for size in range(min(len(old), len(new)), -1, -1):
        found = [dict(zip(js, is_)) for is_ in combinations(range(len(old)), size)
                 for js in combinations(range(len(new)), size)
                 if all(old[i] == new[j] for i, j in zip(is_, js))]
        if found:
            return found


rng = random.Random(26)
for _ in range(1500):
    old = [rng.choice("abc") for _ in range(rng.randrange(6))]
    new = [rng.choice("abc") for _ in range(rng.randrange(6))]
    pairs, options = n.align_lines(old, new)
    found = every_pairing(old, new)
    assert pairs in found, (old, new, pairs)
    for j in range(len(new)):
        assert options[j] == {p.get(j) for p in found}, (old, new, j, options[j])

# Long chapters stay quick, including one replaced from top to bottom.
lines = [f"Line {i} of a long chapter." for i in range(3000)]
for after in (["New."] + lines, [f"Other {i}." for i in range(2900)], ["Same."]*3000):
    began = time.monotonic()
    edit(lines, after, {1500: "a"})
    assert time.monotonic() - began < 10
print("Speakers follow repeated, moved, split and merged lines.")
