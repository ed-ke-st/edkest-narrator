"""Engine for the EdKest Narrator app. JSON lines in on stdin, JSON lines out on stdout.

The core handles synthesis, segmentation and audio cleanup. This worker manages
passage planning, individual takes, generation, cancellation and exports.
"""
from pathlib import Path
import fcntl, gc, json, os, queue, re, sys, threading, traceback, uuid

# Libraries print to stdout. Keep the real one for the protocol and send the rest to stderr.
WIRE = os.fdopen(os.dup(1), "w", encoding="utf-8", buffering=1)
os.dup2(2, 1)
os.umask(0o077)
import numpy as np
import narrator as n
import melody
import singing

n.LANG.update(de="German", fr="French", es="Spanish", it="Italian", pt="Portuguese")
DEFAULTS = dict(temperature=.75, top_p=1.0, top_k=50, repetition_penalty=1.5)
IDLE_SECONDS = 300
cancelled = threading.Event()


class Cancelled(Exception):
    pass


def send(event, **data):
    WIRE.write(json.dumps(dict(event=event, **data), ensure_ascii=False) + "\n")
    WIRE.flush()


class Script:
    """Lets narrator.chapter() read text that isn't in a file."""
    def __init__(self, text):
        self.text = text

    def read_text(self, encoding=None):
        return self.text.replace("\r\n", "\n").replace("\r", "\n")


def split(text, ending, rules=()):
    if not n.spoken(text):
        return []
    atoms = n.chapter(Script(text), ending, separate_repeats=True)
    # Older projects may have a voice attached to a combined passage.
    # Keep that layout when splitting would orphan the saved assignment.
    if rules:
        texts = {line for line, _ in atoms}
        missing = {rule["text"] for rule in rules if rule["text"] not in texts}
        if missing:
            legacy = n.chapter(Script(text), ending)
            if any(line in missing for line, _ in legacy):
                atoms = legacy
    return [(s, .25 if i == 0 else gap) for i, (s, gap) in enumerate(atoms)]


def chapter_assignments(chapter, part):
    rules = chapter.get("assignments", [])
    if rules and "previousText" in chapter:
        before = split(chapter["previousText"], chapter.get("ending", True), chapter.get("assignments", []))
        return n.rebase_assignments(before, part, rules, chapter.get("review") or [], before_text=chapter["previousText"],
                                    after_text=chapter["text"], kept=chapter.get("kept"))
    return rules


class Choice:
    """Which reading of a passage to use."""
    def __init__(self, source, variant, count=None):
        self.variant = int(variant)  # The take to read next with the current settings.
        self.count = count           # Takes that may exist, or None to consider only `variant`.
        self.pin = source.get("pin")    # A reading the user picked, whatever its settings.
        self.last = source.get("last")  # Used when the current settings have no reading yet.

    def takes(self):
        if self.count is None:
            return [self.variant]
        return range(max(int(self.count), self.variant + 1))


def passages_of(req):
    """One text, or several chapters read as one piece."""
    out = []
    readings = {} if "preview" in req else req.get("readings") or {}
    for chapter in req.get("chapters") or [req]:
        part = split(chapter["text"], chapter.get("ending", True), chapter.get("assignments", []))
        if part and out:
            part[0] = (part[0][0], 1.3)
        for text, gap, occurrence, assignment in n.assigned_passages(
                part, chapter_assignments(chapter, part), req.get("preview")):
            voice = assignment["voice"] if assignment else req.get("voice")
            if assignment:
                source = {} if "preview" in req else assignment
                choice = Choice(source, assignment.get("variant", 0), assignment.get("count"))
            else:
                choice = Choice(readings.get(text) or {}, (req.get("variants") or {}).get(text, 0),
                                (req.get("counts") or {}).get(text))
            out.append((text, gap, occurrence, voice, choice))
    return out


def options(req):
    given = req.get("settings") or {}
    return {k: round(type(v)(given.get(k, v)), 3) for k, v in DEFAULTS.items()}


def reference_key(voice):
    if not voice:
        return None
    text = n.clean(voice.get("text") or "")
    source = Path(voice["audio"])
    if not text or not source.is_file():
        return None
    return n.digest(source.read_bytes(), text)


def lookup_voice(cache, voice, resolve):
    """Read each reference once per request, including repeated passages."""
    key = (voice["audio"], voice["text"]) if voice else None
    if key not in cache:
        cache[key] = resolve(voice)
    return cache[key]


def reference(voice):
    key = reference_key(voice)
    if not key:
        raise ValueError("This voice needs a recording and the exact words spoken in it.")
    wav = n.CACHE / f"reference-{key}.wav"
    if not wav.exists():
        tmp = wav.with_suffix(".part.wav")
        n.ffmpeg("-protocol_whitelist", "file,pipe", "-i", voice["audio"], "-vn", "-ac", "1", "-ar", n.RATE, "-c:a", "pcm_s16le", tmp)
        tmp.replace(wav)
    x = n.read_wav(wav)
    if not 3 <= len(x) / n.RATE <= 30.5:
        raise ValueError("Use a recording between 3 and 30 seconds. Aim for 10 to 15.")
    if np.max(np.abs(x)) < .01:
        raise ValueError("This recording is almost silent. Check the microphone and record it again.")
    return wav, n.clean(voice["text"]), key


def passage_file(refkey, code, text, opts, variant):
    key = n.digest(n.REV, "app-v1", refkey, code, text, json.dumps(opts, sort_keys=True), variant)
    return n.CACHE / f"{key}.wav", int(key[:8], 16)


LENGTHS = {}


def saved(path):
    """Seconds of finished audio, or None. Remembers files it has already checked."""
    try:
        stat = path.stat()
        key = (path, stat.st_mtime_ns, stat.st_size)
        if key not in LENGTHS:
            LENGTHS[key] = len(n.read_wav(path)) / n.RATE
        return LENGTHS[key]
    except Exception:
        return None


def recorded(name):
    """A saved reading by file name, if it is still in the cache."""
    if not isinstance(name, str) or not re.fullmatch(r"[0-9a-f]{24}\.wav", name):
        return None
    path = n.CACHE / name
    return path if saved(path) else None


def current_takes(refkey, code, text, opts, choice):
    """Saved takes made with exactly these settings, by take number."""
    if not refkey:
        return {}
    paths = {take: passage_file(refkey, code, text, opts, take)[0] for take in choice.takes()}
    return {take: path for take, path in paths.items() if saved(path)}


def chosen_take(takes, choice):
    return choice.variant if choice.variant in takes else max(takes, default=None)


def resolve(takes, choice):
    """The reading to play: the user's pick, then the current settings, then the last one used."""
    take = chosen_take(takes, choice)
    return recorded(choice.pin) or takes.get(take) or recorded(choice.last)


class Reader(n.Reader):
    def __init__(self):
        super().__init__(None, None)

    def load(self, local_only=False):
        try:
            super().load(local_only=local_only)
        except Exception:
            self.model = None
            raise

    def unload(self):
        if self.model is not None:
            self.model = None
            gc.collect()
            self.mx.clear_cache()

    def read(self, ref, script, code, text, seed, opts):
        self.ref, self.script = ref, script
        return self(code, text, seed, settings=opts)


reader = Reader()


def op_plan(req):
    opts = options(req)
    keys = {}
    out = []
    code = req["language"]
    # Settings and voices that older readings may have been made with, tried once per chapter.
    searches = [(options(search), lookup_voice(keys, search.get("voice"), reference_key))
                for search in req.get("search") or []]
    for i, (text, gap, occurrence, voice, choice) in enumerate(passages_of(req)):
        item = dict(index=i, text=text, gap=gap, occurrence=occurrence, variant=choice.variant)
        takes = current_takes(lookup_voice(keys, voice, reference_key), code, text, opts, choice)
        path = resolve(takes, choice)
        if path:
            item.update(file=str(path), seconds=saved(path), current=path in takes.values())
        item["takes"] = [dict(take=take, file=path.name, seconds=saved(path)) for take, path in takes.items()]
        if searches:
            item["found"] = [dict(search=j, take=take, file=path.name, seconds=saved(path))
                             for j, (given, refkey) in enumerate(searches)
                             for take, path in current_takes(refkey, code, text, given, choice).items()]
        out.append(item)
    result = dict(passages=out)
    if "previousText" in req:
        part = split(req["text"], req.get("ending", True), req.get("assignments", []))
        before = split(req["previousText"], req.get("ending", True), req.get("assignments", []))
        result["assignments"], result["review"] = n.rebase_voices(
            before, part, req.get("assignments", []), req.get("review", []),
            before_text=req["previousText"], after_text=req["text"], kept=req.get("kept"))
    return result


def op_generate(req):
    passages = passages_of(req)
    if not passages:
        raise ValueError("Add some text to read.")
    code, opts = req["language"], options(req)
    only = req.get("only")
    # The same lock as render.py, so two readings never compete for memory.
    with (n.ROOT / "running").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Another reading is running in the Narrator folder. Let it finish first.")
        refs = {}
        for i, (text, _, _, voice, choice) in enumerate(passages):
            if "onlyIndex" in req and i != req["onlyIndex"]:
                continue
            if only is not None and text not in only:
                continue
            path = None if "onlyIndex" in req else recorded(choice.pin)
            if not path:
                ref, script, refkey = lookup_voice(refs, voice, reference)
                variant = choice.variant
                if "onlyIndex" not in req:
                    take = chosen_take(current_takes(refkey, code, text, opts, choice), choice)
                    variant = variant if take is None else take
                path, seed = passage_file(refkey, code, text, opts, variant)
            seconds = saved(path)
            if not seconds:
                if cancelled.is_set():
                    raise Cancelled
                if reader.model is None:
                    send("loading", id=req["id"])
                    reader.load()
                    if cancelled.is_set():
                        raise Cancelled
                send("reading", id=req["id"], index=i, text=text)
                for attempt in range(3):
                    raw = reader.read(ref, script, code, text, (seed + attempt) % 2**32, opts)
                    try:
                        x = n.prepare(raw, text)
                        break
                    except ValueError as exc:
                        print(f"passage {i}: {exc}", file=sys.stderr)
                        if attempt == 2:
                            raise ValueError(
                                f"Passage {i + 1} didn't come out right after three tries. "
                                "Try another take, or reword it.") from exc
                        if cancelled.is_set():
                            raise Cancelled
                if cancelled.is_set():
                    raise Cancelled
                n.write_wav(path, [x])
                if cancelled.is_set():
                    path.unlink(missing_ok=True)
                    raise Cancelled
                seconds = len(x) / n.RATE
            send("passage", id=req["id"], index=i, text=text, file=str(path), seconds=seconds)
    return {}


def op_export(req):
    passages = passages_of(req)
    single = "onlyIndex" in req
    if single:
        index = req["onlyIndex"]
        if type(index) is not int or not 0 <= index < len(passages):
            raise ValueError("Choose a passage in this chapter.")
        passages = [passages[index]]
    if not passages:
        raise ValueError("Generate the audio first.")
    opts = options(req)
    speed = min(1.5, max(.5, float(req.get("speed", 1))))
    pauses = min(4., max(0., float(req.get("pauses", 1))))
    def blocks():
        keys = {}
        for text, gap, _, voice, choice in passages:
            refkey = lookup_voice(keys, voice, reference_key)
            path = resolve(current_takes(refkey, req["language"], text, opts, choice), choice)
            if not path:
                raise ValueError("Some passages haven't been generated yet.")
            if not single:
                yield np.zeros(round(n.RATE * gap * pauses * speed), np.float32)
            yield n.read_wav(path)
        if not single:
            yield np.zeros(round(n.RATE * .85 * speed), np.float32)

    dest = Path(req["path"])
    if dest.suffix.lower() not in (".mp3",".wav"):
        raise ValueError("Export to an MP3 or WAV file.")
    dest.parent.mkdir(parents=True, exist_ok=True)
    joined = n.CACHE / f"app-joined-{os.getpid()}.wav"
    tmp = dest.with_name(f".narrator-{uuid.uuid4().hex}{dest.suffix}")
    try:
        n.write_wav(joined, blocks())
        tempo = ["-af", f"atempo={speed:.3f}"] if abs(speed - 1) > .004 else []
        if dest.suffix.lower() == ".mp3":
            cover = req.get("cover")
            art = ["-i", cover, "-map", "0:a", "-map", "1:v", "-c:v", "mjpeg",
                   "-vf", "scale=800:800:force_original_aspect_ratio=decrease",
                   "-disposition:v", "attached_pic", "-metadata:s:v", "title=Cover",
                   "-metadata:s:v", "comment=Cover (front)"] if cover and Path(cover).is_file() else []
            label = "Озвучено с помощью ИИ." if req["language"] == "ru" else "AI narration."
            n.ffmpeg("-i", joined, *art, *tempo, "-c:a", "libmp3lame", "-b:a", "128k", "-ar", n.RATE,
                     "-id3v2_version", "3", "-metadata", "artist=" + (req.get("author") or ""),
                     "-metadata", "title=" + (req.get("title") or ""), "-metadata", "genre=Spoken Word",
                     "-metadata", "comment=" + label, tmp)
        else:
            n.ffmpeg("-i", joined, *tempo, "-ac", "1", "-ar", n.RATE, "-c:a", "pcm_s16le", tmp)
        tmp.replace(dest)
    finally:
        joined.with_suffix(".part.wav").unlink(missing_ok=True)
        joined.unlink(missing_ok=True)
        tmp.unlink(missing_ok=True)
    return dict(file=str(dest))


clip_answers = queue.Queue()


def op_sing(req):
    def ask_clip(info):
        token = uuid.uuid4().hex
        send("needClip", id=req["id"], token=token, **info)
        while not cancelled.is_set():
            try:
                reply = clip_answers.get(timeout=.15)
            except queue.Empty:
                continue
            if reply.get("token") == token:
                return reply.get("path")
        raise singing.Cancelled()

    score = req.get("score")
    if not isinstance(score, dict):
        raise ValueError("Missing score.")
    backing = req.get("backing")
    output = req.get("output")
    if not backing or not output:
        raise ValueError("Choose a backing track and output folder.")
    base_dir = req.get("baseDir") or str(Path(backing).parent)
    try:
        return singing.render_score(score, base_dir, backing, output, reader=reader, cancel_check=cancelled.is_set,
                                    request_clip=ask_clip if req.get("interactive") else None,
                                    progress=lambda done, total, message: send("progress", id=req["id"], done=done, total=total, message=message))
    except singing.Cancelled:
        raise Cancelled from None


def op_refine_seedvc(req):
    try:
        return singing.refine_with_seedvc(
            req["sourceVocal"],
            req["targetVoice"],
            req["backing"],
            req["output"],
            req["seedvcPython"],
            req["seedvcDir"],
            steps=req.get("steps", 35),
            semi_tone_shift=req.get("semiToneShift", 0),
            cfg_rate=req.get("cfgRate", 0.7),
            backing_start=req.get("backingStart", 0.0),
            backing_end=req.get("backingEnd"),
            backing_gain=req.get("backingGain", 0.7),
            vocal_gain=req.get("vocalGain", 1.0),
            offline=req.get("offline", True),
            cancel_check=cancelled.is_set,
        )
    except singing.Cancelled:
        raise Cancelled from None


def op_export_audio(req):
    source = req.get("source")
    dest = req.get("path")
    if not source or not dest:
        raise ValueError("Choose a source audio file and export path.")
    return singing.export_audio(source, dest, req.get("title", ""), req.get("author", ""))


OPS = dict(plan=op_plan, generate=op_generate, export=op_export,
           sing=op_sing, refine_seedvc=op_refine_seedvc, export_audio=op_export_audio,
           timing=singing.fit_timing,
           transcript=lambda req: singing.suggest_transcript(req["source"]),
           clip_regions=lambda req: singing.suggest_clip_regions_file(req["source"]),
           align_regions=lambda req: singing.align_clip_regions_file(req["source"], req["text"]),
           clean_clip=lambda req: singing.clean_clip_file(req["source"], req["output"]),
           melody=lambda req: singing.detect_melody(req["source"], req["bpm"], req.get("offset", 0), req.get("beatGrid")),
           compose=melody.compose_melody,
           melody_preview=melody.render_melody_preview,
           analyze=lambda req: singing.analyze_file(req["source"], req["kind"]),
           lyrics=lambda req: singing.fit_lyrics(req["text"], req["phrases"], req.get("midi", 60)))


def listen(inbox):
    for line in sys.stdin:
        try:
            req = json.loads(line)
        except ValueError:
            continue
        if req.get("op") == "supplyClip":
            clip_answers.put(req)
        elif req.get("op") == "cancel":
            cancelled.set()
        else:
            if req.get("op") in ("generate", "sing", "refine_seedvc"):
                cancelled.clear()
            inbox.put(req)
    os._exit(0)  # The app has gone. Saved passages are already on disk.


def main():
    n.CACHE.mkdir(parents=True, exist_ok=True)
    generating, quick = queue.Queue(), queue.Queue()

    class Inbox:
        # Planning stays responsive while the model is reading.
        def put(self, req):
            (generating if req.get("op") in ("generate", "sing", "refine_seedvc") else quick).put(req)

    def handle(req):
        try:
            send("done", id=req["id"], **OPS[req["op"]](req))
        except Cancelled:
            send("cancelled", id=req["id"])
        except Exception as exc:
            traceback.print_exc()
            send("error", id=req.get("id"), message=str(exc) or type(exc).__name__)

    def quick_loop():
        while True:
            handle(quick.get())

    threading.Thread(target=listen, args=(Inbox(),), daemon=True).start()
    threading.Thread(target=quick_loop, daemon=True).start()
    send("ready")
    while True:
        try:
            handle(generating.get(timeout=IDLE_SECONDS))
        except queue.Empty:
            reader.unload()  # Give the memory back when nobody is generating.


if __name__ == "__main__":
    main()
