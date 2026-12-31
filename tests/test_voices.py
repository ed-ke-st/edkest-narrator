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
