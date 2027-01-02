"""Exercise the native JSON-lines worker in isolation, using generated tones."""
from pathlib import Path
import json, os, subprocess, sys, tempfile
import numpy as np
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'engine'))
import narrator
FAKE = """
import sys, numpy as np
sys.argv=['engine']; sys.path.insert(0, {app!r})
import native_worker as e
calls=[]
def load(self): self.model=object()
def read(self, ref, script, code, text, seed, opts):
    s=max(.6,len(text)/15)
    return (.15*np.sin(np.arange(int(24000*s))*2*np.pi*(200+seed%200)/24000)).astype('float32')
e.Reader.load=load; e.Reader.read=read; e.Reader.unload=lambda self: None
e.main()
"""

def narrator_path(home, name):
    return home / "Cache" / name

def run():
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        # A stop arriving while the model is reading must not save that take.
        cancellation = '''
import sys, numpy as np
sys.path.insert(0, sys.argv[1])
import native_worker as w
w.n.CACHE.mkdir(parents=True)
w.lookup_voice = lambda cache, voice, fn: ("reference", "words", "test-key")
w.send = lambda *args, **kwargs: None
w.reader.model = object()
def read(*args):
    w.cancelled.set()
    return (.15 * np.sin(np.arange(24000) * .05)).astype("float32")
w.reader.read = read
try:
    w.op_generate(dict(id=1, language="en", text="Short sentence.", voice={}))
    raise AssertionError("cancelled generation completed")
except w.Cancelled:
    pass
assert not list(w.n.CACHE.glob("*.wav")), "cancelled take was saved"
w.cancelled.clear()
w.reader.read = lambda *args: (.15 * np.sin(np.arange(24000) * .05)).astype("float32")
write = w.n.write_wav
def stop_during_write(*args):
    write(*args)
    w.cancelled.set()
w.n.write_wav = stop_during_write
try:
    w.op_generate(dict(id=2, language="en", text="Short sentence.", voice={}))
    raise AssertionError("cancelled write completed")
except w.Cancelled:
    pass
assert not list(w.n.CACHE.glob("*.wav")), "cancelled write left a take"
'''
        cancel_home = tmp / "cancel-home"
        subprocess.run([sys.executable, "-c", cancellation, str(ROOT / "engine")],
                       env=dict(os.environ, EDKEST_HOME=str(cancel_home)), check=True)
        cmd = ["-c", FAKE.format(app=str(ROOT/"engine"))]
        env = dict(os.environ, EDKEST_HOME=str(tmp))
        p = subprocess.Popen([sys.executable, *cmd], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                             env=env, stderr=subprocess.DEVNULL, text=True)
        count = 0
        def ask(op, **kw):
            nonlocal count
            count += 1
            p.stdin.write(json.dumps(dict(id=count, op=op, **kw))+"\n"); p.stdin.flush()
            events = []
            while True:
                line = p.stdout.readline()
                assert line, "engine stopped"
                events.append(json.loads(line))
                if events[-1]["event"] in ("done", "error", "cancelled"): return events
        assert json.loads(p.stdout.readline())["event"] == "ready"
        notes = [dict(beat=0, beats=2), dict(beat=1, beats=2)]
        fixed = ask("timing", bpm=60, offset=0, seconds=4, phrases=[dict(notes=notes)])[-1]
        assert fixed["phrases"][0]["notes"][1]["beat"] == 2, fixed
        wav = tmp / 'test.wav'
        narrator.write_wav(wav,[.2*np.sin(np.arange(narrator.RATE*5)*.11)])
        voice = dict(audio=str(wav), text="A synthetic test.")
        base = dict(language="en", voice=voice)
        base["text"] = "A title.\n\n" + "This paragraph is long enough to stand on its own as a passage, I would think.\n\n"*2 + "The end."
        plan = ask("plan", **base)[-1]["passages"]
        assert plan and all("file" not in x for x in plan)
        assert ask("export", path=str(tmp/"x.wav"), **base)[-1]["event"] == "error"
        done = ask("generate", **base)
        assert done[-1]["event"] == "done", done
        made = [e for e in done if e["event"] == "passage"]
        assert len(made) == len(plan)
        assert all("file" in x for x in ask("plan", **base)[-1]["passages"])
        assert not [e for e in ask("generate", **base) if e["event"] == "reading"], "should reuse saved audio"
        for speed, name in ((1, "a.wav"), (1.25, "b.wav"), (1, "c.mp3")):
            r = ask("export", path=str(tmp/name), speed=speed, title="T", author="A", **base)[-1]
            assert r["event"] == "done" and Path(r["file"]).stat().st_size > 5000, r
        assert (tmp/"b.wav").stat().st_size < (tmp/"a.wav").stat().st_size
        retake = ask("generate", variants={plan[0]["text"]: 1}, **base)
        assert len([e for e in retake if e["event"] == "reading"]) == len([x for x in plan if x["text"] == plan[0]["text"]])
        hot = ask("generate", settings=dict(temperature=1.0), only=[plan[0]["text"]], **base)
        assert len([e for e in hot if e["event"] == "reading"]) == 1
        book = dict(language="en", voice=voice, chapters=[dict(text=base["text"]), dict(text="Another chapter entirely.", ending=False)])
        assert len(ask("plan", **book)[-1]["passages"]) == len(plan) + 1
        made = ask("generate", **book)
        assert [e["text"] for e in made if e["event"] == "reading"] == ["Another chapter entirely."]
        assert ask("export", path=str(tmp/"book.mp3"), **book)[-1]["event"] == "done"
        assert ask("generate", **{**base, "text": "  "})[-1]["event"] == "error"
        assert ask("plan", **{**base, "text": ""})[-1]["passages"] == []
        assert ask("generate", **{**base, "voice": dict(voice, text="")})[-1]["event"] == "error"
        line = "The same line."
        second = dict(audio=str(wav), text="A different reference.")
        # Short duplicates used to disappear into a neighbouring paragraph.
        a, b = "A repeated short paragraph.", "A different short paragraph."
        original = "\n\n".join([a, b, a])
        short_rule = dict(text=a, occurrence=1, voice=second)
        for pos, expected in [(0, 2), (1, 2), (2, 2), (3, 1)]:
            parts = [a, b, a]
            parts.insert(pos, a)
            offset = sum(len(t) + 2 for t in parts[:pos]) if pos < 3 else len(original)
            spans = [[0, 0, offset], [offset, offset + len(a) + 2, len(original) - offset]]
            request = dict(language="en", voice=voice, text="\n\n".join(parts),
                           previousText=original, kept=[x for x in spans if x[2]],
                           assignments=[short_rule])
            result = ask("plan", **request)[-1]
            assert [r["text"] for r in result["passages"]] == parts, result
            assert result["assignments"] == [dict(short_rule, occurrence=expected)] and not result["review"], result
        # Follow a second paste below the original, then one above the spacer.
        parts = [a, b, a]
        rule = short_rule
        for pos, occurrence in [(2, 2), (4, 2), (1, 3)]:
            previous = "\n\n".join(parts)
            offset = min(len(previous), sum(len(t) + 2 for t in parts[:pos]))
            spans = [[0, 0, offset], [offset, offset + len(a) + 2, len(previous) - offset]]
            parts.insert(pos, a)
            request = dict(language="en", voice=voice, text="\n\n".join(parts), previousText=previous,
                           kept=[x for x in spans if x[2]], assignments=[rule])
            result = ask("plan", **request)[-1]
            assert [r["text"] for r in result["passages"]] == parts and not result["review"], result
            rule, = result["assignments"]
            assert rule == dict(short_rule, occurrence=occurrence), result
        assert ask("generate", **request)[-1]["event"] == "done"
        rows = ask("plan", **request)[-1]["passages"]
        assert rows[0]["file"] == rows[1]["file"] == rows[3]["file"] == rows[5]["file"] != rows[4]["file"]
        legacy = dict(language="en", voice=voice, text="\n\n".join([a, b, a, a]),
                      assignments=[dict(text=b+" "+a, occurrence=0, voice=second)])
        assert [r["text"] for r in ask("plan", **legacy)[-1]["passages"]] == [a, b+" "+a, a]
        # A reported insertion before an identical passage must agree across the worker operations.
        repeat = "A repeated sentence with enough words to keep this as a distinct passage in the chapter."
        old_text = repeat + "\n\n" + repeat
        new_text = repeat + "\n\n" + repeat + "\n\n" + repeat
        insert = len(repeat) + 2
        change = dict(language="en", voice=voice, text=new_text, previousText=old_text,
                      kept=[[0, 0, insert], [insert, insert + len(repeat) + 2, len(old_text) - insert]],
                      assignments=[dict(text=repeat, occurrence=1, voice=second)])
        assert ask("generate", **change)[-1]["event"] == "done"
        moved = ask("plan", **change)[-1]
        assert moved["assignments"][0]["occurrence"] == 2 and not moved["review"], moved
        rows = moved["passages"]
        assert len(rows) == 3 and rows[0]["file"] == rows[1]["file"] != rows[2]["file"], rows
        assert ask("export", path=str(tmp/"span.wav"), onlyIndex=2, **change)[-1]["event"] == "done"
        assert np.array_equal(narrator.read_wav(tmp/"span.wav"), narrator.read_wav(rows[2]["file"]))
        preview = dict(prefix=repeat + "\n\n" + repeat + "\n\n", text=repeat)
        assert ask("plan", preview=preview, **change)[-1]["passages"][0]["file"] == rows[2]["file"]
        # A pinned reading must follow the original repeat through paste and undo,
        # even when generation settings change between the two edits.
        pinned_file = rows[2]["file"]
        pin = Path(pinned_file).name
        rule = dict(change["assignments"][0], pin=pin, last=pin, variant=0, count=1)
        paste = dict(change, assignments=[rule], settings=dict(temperature=.82))
        events = ask("generate", **paste)
        assert events[-1]["event"] == "done", events
        assert [e["index"] for e in events if e["event"] == "reading"] == [0], events
        pasted = ask("plan", **paste)[-1]
        assert pasted["assignments"] == [dict(rule, occurrence=2)] and not pasted["review"], pasted
        undo = dict(paste, text=old_text, previousText=new_text, assignments=pasted["assignments"],
                    kept=[[new, old, size] for old, new, size in change["kept"]])
        restored = ask("plan", **undo)[-1]
        assert restored["assignments"] == [rule] and not restored["review"], restored
        for request, plan, index in ((paste, pasted, 2), (undo, restored, 1)):
            passages = plan["passages"]
            assert len(passages) == index + 1
            assert all(p["file"] != pinned_file and p["current"] for p in passages[:index])
            assert passages[index]["file"] == pinned_file and not passages[index]["current"]
            output = tmp / f"pinned-repeat-{index}.wav"
            assert ask("export", path=str(output), onlyIndex=index, **request)[-1]["event"] == "done"
            assert np.array_equal(narrator.read_wav(output), narrator.read_wav(pinned_file))
        replay = ask("generate", **undo)
        assert replay[-1]["event"] == "done" and not any(e["event"] == "reading" for e in replay)
        # Insert at the start and again before the final original. The
        # surviving spans are disjoint, and the pin belongs on occurrence 3.
        twice_pasted = dict(paste, text=repeat + "\n\n" + new_text,
                            kept=[[0, insert, insert], [insert, 3 * insert, len(repeat)]])
        multi = ask("plan", **twice_pasted)[-1]
        assert multi["assignments"] == [dict(rule, occurrence=3)] and not multi["review"], multi
        assert [p["file"] == pinned_file for p in multi["passages"]] == [False, False, False, True]
        # Six histories give the same four paragraphs. Check every selection
        # against a standalone voice preview, which intentionally ignores pins.
        assert ask("generate", language="en", voice=second, text=repeat, settings=paste["settings"])[-1]["event"] == "done"
        expected_previews = [
            ask("plan", language="en", voice=v, text=repeat, settings=paste["settings"])[-1]["passages"][0]["file"]
            for v in (voice, second)
        ]
        assert expected_previews[0] != expected_previews[1]
        for first in range(3):
            for last in range(first + 1, 4):
                history = dict(twice_pasted, kept=[[0, first * insert, len(repeat)],
                                                  [insert, last * insert, len(repeat)]])
                plan = ask("plan", **history)[-1]
                assert plan["assignments"] == [dict(rule, occurrence=last)] and not plan["review"]
                for i, passage in enumerate(plan["passages"]):
                    assert (passage["file"] == pinned_file) == (i == last)
                    selection = dict(prefix=(repeat + "\n\n") * i, text=repeat)
                    sample = ask("plan", preview=selection, **history)[-1]["passages"]
                    assert len(sample) == 1 and sample[0]["file"] == expected_previews[i == last], sample
                    output = tmp / f"history-{first}-{last}-{i}.wav"
                    assert ask("export", path=str(output), onlyIndex=i, **history)[-1]["event"] == "done"
                    assert np.array_equal(narrator.read_wav(output), narrator.read_wav(passage["file"]))
                # Undo both insertions without regenerating either surviving reading.
                inverse = dict(history, previousText=history["text"], text=old_text,
                               assignments=plan["assignments"],
                               kept=[[b, a, size] for a, b, size in history["kept"]])
                reverted = ask("plan", **inverse)[-1]
                assert reverted["assignments"] == [rule] and not reverted["review"], reverted
                assert [p["file"] for p in reverted["passages"]] == [expected_previews[0], pinned_file]
                events = ask("generate", **inverse)
                assert events[-1]["event"] == "done" and not any(e["event"] == "reading" for e in events)
        # Corrupt only the final anchor. Partial evidence must not remove review warnings.
        broken = dict(twice_pasted, kept=[twice_pasted["kept"][0], [insert, 3 * insert, len(repeat) + 1]])
        ordinary = ask("plan", **dict(twice_pasted, kept=None))[-1]
        fallback = ask("plan", **broken)[-1]
        assert fallback["review"] == ordinary["review"] and fallback["review"], fallback
        assert fallback["assignments"] == ordinary["assignments"]
        mixed = dict(language="en", voice=voice, text=line+"\n\n"+line,
                     assignments=[dict(text=line, occurrence=1, voice=second)])
        assert ask("generate", **mixed)[-1]["event"] == "done"
        pair = ask("plan", **mixed)[-1]["passages"]
        assert pair[0]["file"] != pair[1]["file"]
        assert ask("export", path=str(tmp/"mixed.wav"), **mixed)[-1]["event"] == "done"
        preview = dict(prefix=line+"\n\n", text=line)
        assert ask("plan", preview=preview, **mixed)[-1]["passages"][0]["file"] == pair[1]["file"]
        mixed["assignments"][0]["variant"] = 1
        assert not any(e["event"] == "reading" for e in ask("generate", onlyIndex=0, **mixed))
        assert ask("generate", onlyIndex=1, **mixed)[-1]["event"] == "done"
        new = ask("plan", **mixed)[-1]["passages"]
        assert pair[0]["file"] == new[0]["file"] and pair[1]["file"] != new[1]["file"]
        partial = dict(mixed, text=mixed["text"]+"\n\nUnfinished.")
        assert ask("export", path=str(tmp/"single.wav"), onlyIndex=1, **partial)[-1]["event"] == "done"
        assert np.array_equal(narrator.read_wav(tmp/"single.wav"), narrator.read_wav(new[1]["file"]))
        assert ask("export", path=str(tmp/"single.mp3"), onlyIndex=1, speed=1.25, **partial)[-1]["event"] == "done"
        assert (tmp/"single.mp3").stat().st_size > 1000
        for index in (-1, 2, 3):
            assert ask("export", path=str(tmp/"bad.wav"), onlyIndex=index, **partial)[-1]["event"] == "error"
        # A reading stays usable after the settings or voice change, and a pick wins over both.
        reading = lambda path: narrator.read_wav(path)
        def exported(**kw):
            assert ask("export", path=str(tmp/"kept.wav"), onlyIndex=0, **kw)[-1]["event"] == "done"
            return reading(tmp/"kept.wav")
        line = "Keep this reading."
        keep = dict(language="en", voice=voice, text=line)
        calm, lively = dict(temperature=.6), dict(temperature=.95)
        ask("generate", settings=calm, **keep)
        old = ask("plan", settings=calm, **keep)[-1]["passages"][0]
        name = Path(old["file"]).name
        assert old["current"] and [t["file"] for t in old["takes"]] == [name]
        changed = ask("plan", settings=lively, **keep)[-1]["passages"][0]
        assert "file" not in changed and changed["takes"] == []
        last = {line: dict(last=name)}
        for kw in (dict(settings=lively), dict(settings=calm, voice=second), dict(settings=calm, voice=None)):
            kw = dict(keep, readings=last, **{k: v for k, v in kw.items() if k != "voice"}) | kw
            stale = ask("plan", **kw)[-1]["passages"][0]
            assert stale["file"] == old["file"] and stale["current"] is False, stale
            assert np.array_equal(exported(**kw), reading(old["file"]))
        # Generating replaces a leftover reading. It never replaces one the user picked.
        pinned = {line: dict(pin=name)}
        assert not [e for e in ask("generate", settings=lively, readings=pinned, **keep) if e["event"] == "reading"]
        assert [e for e in ask("generate", settings=lively, readings=last, **keep) if e["event"] == "reading"]
        fresh = ask("plan", settings=lively, readings=last, **keep)[-1]["passages"][0]
        assert fresh["current"] and fresh["file"] != old["file"]
        picked = ask("plan", settings=lively, readings=pinned, **keep)[-1]["passages"][0]
        assert picked["file"] == old["file"] and not picked["current"] and len(picked["takes"]) == 1
        assert np.array_equal(exported(settings=lively, readings=pinned, **keep), reading(old["file"]))
        assert ask("plan", settings=lively, readings=pinned, preview=dict(prefix="", text=line), **keep)[-1]["passages"][0]["current"]
        # New take reads again even while an older reading is picked.
        again = ask("generate", settings=lively, readings=pinned, variants={line: 1}, counts={line: 2}, onlyIndex=0, **keep)
        assert [e for e in again if e["event"] == "reading"]
        both = ask("plan", settings=lively, variants={line: 1}, counts={line: 2}, **keep)[-1]["passages"][0]
        assert [t["take"] for t in both["takes"]] == [0, 1] and both["file"] == str(narrator_path(tmp, both["takes"][1]["file"]))
        # A take number from other settings falls back to a take that exists, without reading again.
        other = dict(settings=calm, variants={line: 1}, counts={line: 2}, **keep)
        assert ask("plan", **other)[-1]["passages"][0]["file"] == old["file"]
        assert not [e for e in ask("generate", **other) if e["event"] == "reading"]
        # Readings made before the app kept a list are found by trying likely settings.
        search = [dict(settings=calm, voice=voice), dict(settings=lively, voice=voice), dict(settings=calm, voice=second)]
        found = ask("plan", counts={line: 2}, search=search, **keep)[-1]["passages"][0]["found"]
        assert [(f["search"], f["take"]) for f in found] == [(0, 0), (1, 0), (1, 1)] and found[0]["file"] == name
        for bad in ("../"+name, "missing", "0"*24+".wav", 5):
            assert "file" not in ask("plan", readings={line: dict(pin=bad, last=bad)}, **keep)[-1]["passages"][0]
        # An assigned line keeps its own pick, apart from the same line in the default voice.
        twice = dict(keep, text=line+"\n\n"+line, settings=lively,
                     assignments=[dict(text=line, occurrence=1, voice=second, pin=name)])
        rows = ask("plan", **twice)[-1]["passages"]
        assert rows[0]["current"] and rows[1]["file"] == old["file"] and not rows[1]["current"]
        reworded = ask("plan", **dict(twice, previousText=twice["text"], text=line+"\n\nNew words here."))[-1]
        assert "pin" not in reworded["assignments"][0] and "file" not in reworded["passages"][1]
        line = "The same line."
        revised = dict(mixed, previousText=mixed["text"], text=line+"\n\nRewritten line.")
        changed = ask("plan", **revised)[-1]
        assert changed["assignments"][0]["text"] == "Rewritten line."
        assert changed["assignments"][0]["voice"] == second
        assert changed["passages"][0]["file"] == pair[0]["file"]
        assert ask("generate", **revised)[-1]["event"] == "done"
        assert ask("export", path=str(tmp/"revised.wav"), **revised)[-1]["event"] == "done"
        assert ask("plan", **dict(revised, text="Intro.\n\n"+mixed["text"]))[-1]["assignments"][0]["occurrence"] == 1
        long = "This opening paragraph is long enough that the planner keeps it apart from its neighbours."
        same = "This repeated line is also long enough to stay a passage of its own in the plan, every time."
        script = lambda *lines: "\n\n".join(lines)
        voiced = dict(language="en", voice=voice, previousText=script(long, same, long, same),
                      assignments=[dict(text=same, occurrence=1, voice=second, ruleIndex=0)])
        moved = ask("plan", **voiced, text=script(long, same, same, long, same))[-1]
        assert [(r["occurrence"], r["ruleIndex"]) for r in moved["assignments"]] == [(2, 0)] and moved["review"] == []
        guess = ask("plan", **dict(voiced, previousText=script(long, same, same)),
                    text=script(long, same, same, same))[-1]
        assert guess["review"] == [dict(text=same, occurrence=1), dict(text=same, occurrence=2)], guess
        later = ask("plan", language="en", voice=voice, review=guess["review"], assignments=guess["assignments"],
                    previousText=script(long, same, same, same), text=script("Rewritten. "+long, same, same, same))[-1]
        assert later["review"] == guess["review"] and later["assignments"] == guess["assignments"]
        for code in ("ru","de","fr","es","it","pt"):
            assert ask("generate", **{**base, "language": code, "text": "Test."})[-1]["event"] == "done"
        # Singing and export_audio ops on native_worker
        song_out = tmp / "song_take"
        song_score = dict(
            bpm=120, offset=0.1, defaultVoice="v",
            voices={"v": {"ah": str(wav)}},
            phrases=[dict(notes=[dict(beat=0, beats=1, midi=60, lyric="ah")])],
        )
        sing_events = ask("sing", score=song_score, backing=str(wav), baseDir=str(tmp), output=str(song_out))
        sing_res = sing_events[-1]
        updates = [e for e in sing_events if e["event"] == "progress"]
        assert any(e["message"] == "Rendering notes" and e["total"] == 1 for e in updates), updates
        assert updates[-1]["message"] == "Mixing audio" and updates[-1]["done"] == 1
        assert sing_res["event"] == "done" and Path(sing_res["mix"]).is_file() and Path(sing_res["vocal"]).is_file()
        assert sing_res["noteSources"] == ["clip"], sing_res
        # Pause after one note, run cleanup concurrently, then resume only the missing note.
        repair = dict(song_score, phrases=song_score["phrases"] + [
            dict(voice="second", notes=[dict(beat=i, beats=1, midi=62, lyric="I") for i in (1, 2)])])
        for stop in (False, True):
            count += 1
            job = count
            dest = tmp / ("cancel-repair" if stop else "resume-repair")
            def post(**fields):
                p.stdin.write(json.dumps(fields)+"\n")
                p.stdin.flush()
            post(id=job, op="sing", interactive=True, score=repair, backing=str(wav), output=str(dest))
            progress = []
            while True:
                event = json.loads(p.stdout.readline())
                if event["event"] == "needClip":
                    assert event["voice"] == "second" and event["index"] == 1 and event["lyric"] == "I"
                    assert "eye" in event["hint"]
                    if stop:
                        post(op="cancel")
                    else:
                        cleaned = tmp/"resume.wav"
                        assert ask("clean_clip", source=str(wav), output=str(cleaned))[-1]["event"] == "done"
                        post(op="supplyClip", token=event["token"], path=str(cleaned))
                elif event["event"] == "progress":
                    if event["message"] == "Rendering notes": progress.append(event["done"])
                else:
                    assert event["event"] == ("cancelled" if stop else "done"), event
                    break
            assert progress == ([0, 1] if stop else [0, 1, 2])
            assert (dest/"Mix.wav").exists() != stop
        # Ensure cancel before sing is cleared when a new sing op starts
        p.stdin.write(json.dumps(dict(op="cancel")) + "\n"); p.stdin.flush()
        sing_res2 = ask("sing", score=song_score, backing=str(wav), baseDir=str(tmp), output=str(tmp / "song_take2"))[-1]
        assert sing_res2["event"] == "done", sing_res2
        align_res = ask("align_regions", source=str(wav), text="ah")[-1]
        assert align_res["event"] == "done" and len(align_res["regions"]) == 1 and align_res["regions"][0]["lyric"] == "ah"
        exp_res = ask("export_audio", source=sing_res["mix"], path=str(tmp / "song.mp3"), title="Song", author="QA")[-1]
        assert exp_res["event"] == "done" and (tmp / "song.mp3").stat().st_size > 1000
        # Optional external Seed-VC refinement op with mock inference.py
        mock_vc = tmp / "mock_seedvc"
        mock_vc.mkdir()
        (mock_vc / "inference.py").write_text(
            "import argparse, math, struct\n"
            "from pathlib import Path\n"
            "p = argparse.ArgumentParser()\n"
            "for a in ('--source','--target','--output','--f0-condition','--diffusion-steps','--inference-cfg-rate','--length-adjust','--semi-tone-shift','--auto-f0-adjust'):\n"
            "    p.add_argument(a)\n"
            "args = p.parse_args()\n"
            "sr = 44100; frames = sr // 2\n"
            "pcm = struct.pack(f'<{frames}f', *[0.3 * math.sin(2*math.pi*440*i/sr) for i in range(frames)])\n"
            "hdr = struct.pack('<4sI4s4sIHHIIHH4sI', b'RIFF', 36+len(pcm), b'WAVE', b'fmt ', 16, 3, 1, sr, sr*4, 4, 32, b'data', len(pcm))\n"
            "(Path(args.output) / 'vc.wav').write_bytes(hdr + pcm)\n"
        )
        vc_res = ask(
            "refine_seedvc",
            sourceVocal=sing_res["vocal"],
            targetVoice=str(wav),
            backing=str(wav),
            output=str(tmp / "song_vc"),
            seedvcPython=sys.executable,
            seedvcDir=str(mock_vc),
            steps=35,
            semiToneShift=0,
        )[-1]
        assert vc_res["event"] == "done" and vc_res["refined"] is True and Path(vc_res["mix"]).is_file(), vc_res
        clean_out = tmp / "cleaned_syllable.wav"
        clean_res = ask("clean_clip", source=str(wav), output=str(clean_out))[-1]
        assert clean_res["event"] == "done" and clean_out.is_file() and clean_res["duration"] > 0.15, clean_res
        p.stdin.close(); p.wait(10)
        print("Native worker protocol, retakes, cache and exports passed with tones.")

if __name__=="__main__":
    run()
