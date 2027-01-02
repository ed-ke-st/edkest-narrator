"""EdKest Narrator • private, resumable author readings for Apple silicon."""
from collections import Counter
from difflib import SequenceMatcher
from pathlib import Path
import hashlib, inspect, os, re, shutil, subprocess, wave
import numpy as np

for flag in ('HF_HUB_DISABLE_TELEMETRY', 'HF_HUB_DISABLE_IMPLICIT_TOKEN', 'DO_NOT_TRACK'):
    os.environ.setdefault(flag, '1')

ROOT = Path(os.environ.get("EDKEST_HOME") or Path.home() / "Library/Application Support/EdKest Narrator")
CACHE = ROOT / "Cache"
RATE = 24000
MODEL = "mlx-community/Qwen3-TTS-12Hz-0.6B-Base-bf16"
REV = "1eccf1cb2519b5a4e8a95b5f0544f3303568164f"
LANG = {"ru": "Russian", "en": "English"}
LABEL = {"ru": "Озвучено с помощью ИИ.", "en": "AI-generated narration."}


def clean(s):
    return " ".join(s.split())

PAUSE = re.compile(r"\[\[pause:(0\.25|0\.5|1)\]\]")

def validate_markers(text):
    """Reserve double-bracket commands while leaving ordinary brackets alone."""
    remaining = PAUSE.sub(" ", text)
    if re.search(r"\[\[\s*(?:pause\b|[a-z]+\s*:)", remaining, re.IGNORECASE):
        raise ValueError("Check the marker. Use [[pause:0.25]], [[pause:0.5]] or [[pause:1]], or remove it.")

def spoken(text):
    return clean(PAUSE.sub(" ", text))

def marked_paragraphs(text):
    """Carry standalone cues to the next phrase. Ignore cues at the edges."""
    validate_markers(text)
    pending = None
    seen = False
    for paragraph in re.split(r"\n\s*\n", text):
        parts = []
        pieces = PAUSE.split(paragraph)
        for i in range(0, len(pieces), 2):
            if i:
                pending = float(pieces[i-1])
            phrase = clean(pieces[i])
            if phrase:
                parts.append((phrase, pending if seen else None))
                seen = True
                pending = None
        if parts:
            yield parts

def rebase_assignments(before, after, assignments, review=(), *, before_text=None, after_text=None, kept=None):
    """Keep the speaker on a rewritten line and follow unchanged lines past insertions."""
    return rebase_voices(before, after, assignments, review, before_text=before_text, after_text=after_text, kept=kept)[0]

def align_lines(old, new):
    """Pair identical lines in order. Also report every pairing that would fit equally well."""
    start, end_old, end_new = 0, len(old), len(new)
    while start < min(end_old, end_new) and old[start] == new[start]:
        start += 1
    while end_old > start and end_new > start and old[end_old-1] == new[end_new-1]:
        end_old -= 1
        end_new -= 1
    # A repeated line beside the edit could be the one that moved, so compare it too.
    window = set(old[start:end_old] + new[start:end_new])
    while start and window and old[start-1] in window:
        start -= 1
    while end_old < len(old) and window and old[end_old] in window:
        end_old += 1
        end_new += 1
    pairs = {j: j for j in range(start)}
    pairs.update((end_new+k, end_old+k) for k in range(len(old)-end_old))
    options = {j: {i} for j, i in pairs.items()}
    a, b = old[start:end_old], new[start:end_new]
    if len(a)*len(b) > 4_000_000:
        # Too large to compare every pairing. Treat repeated lines as unsure.
        for i, j, size in SequenceMatcher(None, a, b, autojunk=False).get_matching_blocks():
            pairs.update((start+j+k, start+i+k) for k in range(size))
        places = {}
        for i, text in enumerate(a, start):
            places.setdefault(text, set()).add(i)
        repeated = {text for text, count in Counter(b).items() if count > 1}
        for j, text in enumerate(b, start):
            if text in places:
                unsure = len(places[text]) > 1 or text in repeated
                options[j] = places[text] | {None} if unsure else {pairs.get(j)}
        return pairs, options

    codes = {}
    x = np.array([codes.setdefault(t, len(codes)) for t in a], dtype=np.int64)
    y = np.array([codes.setdefault(t, len(codes)) for t in b], dtype=np.int64)

    def table(x, y):
        best = np.zeros((len(x)+1, len(y)+1), dtype=np.int32)
        for i in range(len(x)):
            row = np.maximum(best[i, 1:], best[i, :-1] + (y == x[i]))
            best[i+1, 1:] = np.maximum.accumulate(row)
        return best

    before = table(x, y)
    after = table(x[::-1], y[::-1])[::-1, ::-1]
    total = before[-1, -1]
    for j in range(len(b)):
        fits = (x == y[j]) & (before[:-1, j] + 1 + after[1:, j+1] == total)
        options[start+j] = {start+int(i) for i in np.flatnonzero(fits)}
        if (before[:, j] + after[:, j+1] == total).any():
            options[start+j].add(None)
    i = j = 0
    while i < len(a) and j < len(b):
        if a[i] == b[j] and after[i, j] == 1 + after[i+1, j+1]:
            pairs[start+j] = start+i
            i, j = i+1, j+1
        elif after[i, j+1] == after[i, j]:
            j += 1
        else:
            i += 1
    return pairs, options

def _passage_ranges(raw, atoms):
    """Map spoken passage characters to raw offsets; reject any uncertain mapping."""
    markers = iter(PAUSE.finditer(raw))
    marker = next(markers, None)
    chars, offsets = [], []
    i = 0
    while i < len(raw):
        if marker is not None and i == marker.start():
            i = marker.end()
            marker = next(markers, None)
            continue
        if not raw[i].isspace():
            chars.append(raw[i])
            offsets.append(i)
        i += 1
    spoken = ["".join(c for c in text if not c.isspace()) for text, _ in atoms]
    if "".join(chars) != "".join(spoken) or any(not part for part in spoken):
        return None
    ranges, cursor = [], 0
    for part in spoken:
        end = cursor + len(part)
        ranges.append((offsets[cursor], offsets[end - 1] + 1))
        cursor = end
    return ranges


def _align_kept(before, after, before_text, after_text, kept, assignments, review):
    """Use validated untouched raw spans as anchors, or return None for ordinary matching."""
    if not isinstance(before_text, str) or not isinstance(after_text, str) or not isinstance(kept, list) or len(kept) > 256:
        return None
    old_ranges, new_ranges = _passage_ranges(before_text, before), _passage_ranges(after_text, after)
    if old_ranges is None or new_ranges is None:
        return None
    old_end = new_end = 0
    for span in kept:
        if not isinstance(span, list) or len(span) != 3 or any(type(v) is not int for v in span):
            return None
        old, new, size = span
        if size <= 0 or old < old_end or new < new_end or old + size > len(before_text) or new + size > len(after_text):
            return None
        if before_text[old:old + size] != after_text[new:new + size]:
            return None
        old_end, new_end = old + size, new + size
    by_range = {bounds: j for j, bounds in enumerate(new_ranges)}
    anchors = {}
    for i, (start, end) in enumerate(old_ranges):
        for old, new, size in kept:
            if old <= start and end <= old + size:
                target = (new + start - old, new + end - old)
                j = by_range.get(target)
                if j is not None and before[i][0] == after[j][0]:
                    anchors[j] = i
                break
    if len(set(anchors.values())) != len(anchors):
        return None
    old_keys = [(t, occurrence) for t, _, occurrence, _ in assigned_passages(before, [])]
    protected = {(r.get("text"), r.get("occurrence")) for r in assignments} | {
        (r.get("text"), r.get("occurrence")) for r in review}
    old_count, new_count = Counter(t for t, _ in before), Counter(t for t, _ in after)
    for i, (text, occurrence) in enumerate(old_keys):
        if (text, occurrence) in protected and (old_count[text] > 1 or new_count[text] > 1) and i not in anchors.values():
            return None
    pairs, options = {}, {}
    old_start = new_start = 0
    for j, i in sorted(anchors.items()) + [(len(after), len(before))]:
        if i < old_start or j < new_start:
            return None
        sub_pairs, sub_options = align_lines([t for t, _ in before[old_start:i]], [t for t, _ in after[new_start:j]])
        pairs.update((new_start + k, old_start + v) for k, v in sub_pairs.items())
        options.update((new_start + k, {None if v is None else old_start + v for v in values})
                       for k, values in sub_options.items())
        if j < len(after):
            pairs[j], options[j] = i, {i}
        old_start, new_start = i + 1, j + 1
    return pairs, options


def rebase_voices(before, after, assignments, review=(), *, before_text=None, after_text=None, kept=None):
    """Carry speakers through an edit. Returns the rules and the passages whose speaker is a guess.

    A line keeps its speaker when it is unchanged, moved, rewritten one for one or split.
    When repeated or merged lines leave more than one answer, the likeliest speaker stays
    and the passage is listed for review.
    """
    def keys(atoms):
        return [(text, occurrence) for text, _, occurrence, _ in assigned_passages(atoms, [])]

    old, new = keys(before), keys(after)
    rules = {(rule["text"], rule["occurrence"]): rule for rule in assignments}
    speakers = [rules.get(key) for key in old]
    pending = {(item["text"], item["occurrence"]) for item in review}

    def voice(i):
        # An assigned voice that is missing still differs from the default.
        return (speakers[i]["voice"],) if i is not None and speakers[i] else None

    def differ(sources):
        voices = [voice(i) for i in sources]
        return any(v != voices[0] for v in voices[1:])

    a, b = [text for text, _ in old], [text for text, _ in new]
    anchored = _align_kept(before, after, before_text, after_text, kept, assignments, review)
    source, options = anchored if anchored is not None else align_lines(a, b)
    old_count, new_count = Counter(a), Counter(b)
    unique = {text for text in old_count if old_count[text] == 1 and new_count[text] == 1}
    unsure = {j for j, found in options.items() if b[j] not in unique and differ(list(found))}
    # Edited regions sit between the pairs found above.
    regions = []
    last_i = last_j = -1
    for j, i in sorted(source.items()) + [(len(b), len(a))]:
        regions.append((range(last_i+1, i), range(last_j+1, j)))
        last_i, last_j = i, j
    # A line that appears once on each side is the same line, even if it moved.
    places = {text: i for i, text in enumerate(a)}
    for j, text in enumerate(b):
        if j not in source and text in unique:
            source[j] = places[text]
    used = set(source.values())
    for left, right in regions:
        left = [i for i in left if i not in used]
        right = [j for j in right if j not in source]
        if not left or not right:
            continue
        old_words = [(word, i) for i in left for word in a[i].split()]
        new_words = [(word, j) for j in right for word in b[j].split()]
        shared = {j: Counter() for j in right}
        blocks = SequenceMatcher(None, [w for w, _ in old_words], [w for w, _ in new_words],
                                 autojunk=False).get_matching_blocks()
        for i, j, size in blocks:
            for k in range(size):
                shared[new_words[j+k][1]][old_words[i+k][1]] += 1
        for place, j in enumerate(right):
            found = shared[j]
            if found and 2*sum(found.values()) >= len(b[j].split()):
                source[j] = found.most_common(1)[0][0]
                if differ(list(found)):
                    unsure.add(j)
            elif len(left) == len(right):
                source[j] = left[place]
        # Keep a speaker whose line has no clear successor, on the nearest free line.
        kept = {source[j] for j in right if j in source}
        for place, i in enumerate(left):
            free = [j for j in right if j not in source]
            if speakers[i] and i not in kept and free:
                target = right[min(place, len(right)-1)]
                j = min(free, key=lambda j: abs(j-target))
                source[j] = i
                unsure.add(j)
    result, flagged = [], []
    for j, (text, occurrence) in enumerate(new):
        i = source.get(j)
        if i is not None and speakers[i]:
            updated = dict(speakers[i], text=text, occurrence=occurrence)
            if a[i] != text:
                if "variant" in updated:
                    updated["variant"] = 0
                for key in ("count", "pin", "last"):  # These belong to the old words.
                    updated.pop(key, None)
            result.append(updated)
        if j in unsure or (i is not None and old[i] in pending):
            flagged.append(dict(text=text, occurrence=occurrence))
    return result, flagged

def assigned_passages(atoms, assignments, preview=None):
    """Match within one chapter. A preview keeps the voices of the original passages."""
    overrides = {(item["text"], item["occurrence"]): item for item in assignments}
    occurrences = {}
    offset = 0
    first_gap = None
    if preview is not None:
        prefix = preview["prefix"]
        selection = preview["text"]
        validate_markers(prefix)
        validate_markers(selection)
        end = len(spoken(prefix + selection))
        start = end - len(spoken(selection))
    for text, gap in atoms:
        occurrence = occurrences.get(text, 0)
        occurrences[text] = occurrence + 1
        assignment = overrides.get((text, occurrence))
        if preview is not None:
            if offset == 0:
                first_gap = gap
            piece = text[max(0, start - offset):max(0, end - offset)].strip()
            offset += len(text) + 1
            if not piece:
                continue
            text = piece
            if first_gap is not None:
                gap = first_gap
                first_gap = None
        yield text, gap, occurrence, assignment

def digest(*parts):
    h = hashlib.sha256()
    for part in parts:
        data = part if isinstance(part, bytes) else str(part).encode()
        h.update(len(data).to_bytes(8, "big"))
        h.update(data)
    return h.hexdigest()[:24]

def ffmpeg(*args):
    exe = shutil.which("ffmpeg")
    if not exe:
        from imageio_ffmpeg import get_ffmpeg_exe
        exe = get_ffmpeg_exe()
    subprocess.run([exe, "-hide_banner", "-loglevel", "error", "-nostdin", "-y",
                    *map(str, args)], check=True)

def read_wav(path):
    with wave.open(str(path), "rb") as w:
        if (w.getframerate(), w.getsampwidth(), w.getnchannels()) != (RATE, 2, 1):
            raise ValueError(f"Unexpected audio format in {path}")
        data = w.readframes(w.getnframes())
        if len(data) != 2*w.getnframes() or len(data)<2400:
            raise ValueError(f"Incomplete audio in {path}")
        return np.frombuffer(data, dtype="<i2").astype(np.float32)/32768

def write_wav(path, blocks):
    tmp = path.with_suffix(".part.wav")
    with wave.open(str(tmp), "wb") as w:
        w.setparams((1,2,RATE,0,"NONE","not compressed"))
        for x in blocks:
            w.writeframes((np.clip(x,-1,1)*32767).round().astype("<i2").tobytes())
    tmp.replace(path)

def split_text(t, limit=280):
    if len(t)<=limit:
        return [t]
    bits=[]
    while len(t)>limit:
        head=t[:limit+1]
        cut=0
        for pattern in [r'[.!?…][»”"]?\s',r'[,—:]\s',r'\s']:
            spots=[m.end()-1 for m in re.finditer(pattern,head) if m.start()>=80]
            if spots:
                cut=spots[-1]
                break
        if not cut:
            raise ValueError("Please add a space in an unusually long word.")
        bits.append(t[:cut])
        t=t[cut+1:]
    return bits+[t]

def chapter(path, last=False, *, separate_repeats=False):
    text = path.read_text(encoding="utf-8-sig")
    paras = list(marked_paragraphs(text))
    if not paras:
        raise ValueError(f"Empty chapter {path}")
    # Native voice assignments address repeated passages by occurrence.
    # Do not absorb either side of a repeated paragraph into a neighbour.
    counts = Counter(tuple(part for part, _ in para) for para in paras) if separate_repeats else {}
    repeated = {i for i, para in enumerate(paras)
                if counts.get(tuple(part for part, _ in para), 0) > 1}
    # Separate the opening title and byline, and let the last punch line breathe.
    atoms=[]
    for i,p in enumerate(paras):
        for part, cue in p:
            for j, s in enumerate(split_text(part)):
                gap = .20 if j else .42
                if i == 1 and not j: gap = .70
                if last and i == len(paras)-1 and not j: gap = 1.15
                if cue is not None and not j:
                    gap = cue
                if (atoms and gap == .42 and i not in repeated and i-1 not in repeated
                        and len(atoms[-1][0]) < 78 and len(s)+len(atoms[-1][0]) < 240):
                    old, pause = atoms.pop()
                    atoms.append((old+" "+s, pause))
                else:
                    atoms.append((s, gap))
    assert " ".join(s for s,_ in atoms)==spoken(text)
    return atoms

class Reader:
    def __init__(self,ref,script):
        self.ref,self.script=ref,script
        self.model=None

    def load(self, local_only=False):
        from huggingface_hub import snapshot_download
        opts=dict(repo_id=MODEL,revision=REV,allow_patterns=["*.json","*.txt","*.safetensors","speech_tokenizer/*"])
        marker=CACHE/("model-"+REV)
        folder=None
        if marker.is_file():
            old=Path(marker.read_text())
            if (old/"model.safetensors").is_file() and list((old/"speech_tokenizer").glob("*.safetensors")):
                folder=str(old)
        if not folder:
            if local_only:
                try:
                    folder=snapshot_download(**opts, local_files_only=True)
                except Exception as exc:
                    raise ValueError("The local voice model is missing. Set up narration before singing lyrics.") from exc
            else:
                print("Preparing the local model. The first download is about 2.5 GB.")
                folder=snapshot_download(**opts)
            marker.write_text(str(folder))
        os.environ["HF_HUB_OFFLINE"]="1"
        os.environ["TRANSFORMERS_OFFLINE"]="1"
        from mlx_audio.tts.utils import load_model
        import mlx.core as mx
        self.mx=mx
        self.model=load_model(str(folder))
        self.params=inspect.signature(self.model.generate).parameters

    def __call__(self,code,text,seed,settings=None):
        if self.model is None: self.load()
        self.mx.random.seed(seed)
        options=dict(text=text,ref_audio=str(self.ref),ref_text=self.script)
        key="language" if "language" in self.params else "lang_code"
        options[key]=LANG[code].lower()
        if "temperature" in self.params: options["temperature"]=.75
        if "max_tokens" in self.params: options["max_tokens"]=max(160, int(len(text)*2.5+90))
        if settings:
            accepts_kwargs=any(p.kind==inspect.Parameter.VAR_KEYWORD for p in self.params.values())
            for key, value in settings.items():
                if key in self.params or accepts_kwargs:
                    options[key]=value
                else:
                    raise ValueError(f"The installed model does not expose {key}.")
        blocks=[]
        for r in self.model.generate(**options):
            if getattr(r,"sample_rate",RATE)!=RATE:
                raise ValueError("Expected 24 kHz from Qwen3-TTS.")
            blocks.append(np.asarray(r.audio.astype(self.mx.float32)).reshape(-1).copy())
        if not blocks: raise ValueError("The model returned no audio.")
        x=np.concatenate(blocks)
        self.mx.clear_cache()
        return x

def prepare(x,text):
    if not x.size or not np.isfinite(x).all() or np.max(np.abs(x))<.003:
        raise ValueError("No usable speech")
    # Keep breaths and quiet consonants. Trim only the outer edges.
    active=np.flatnonzero(np.abs(x)>max(.0006,.002*np.max(np.abs(x))))
    x=x[max(0,active[0]-1200):active[-1]+2160].copy()
    seconds=len(x)/RATE
    if seconds<max(.18,len(text)/38) or seconds>max(8,len(text)/4.3+2):
        raise ValueError(f"Unexpected duration of {seconds:.1f}s")
    fade=np.linspace(0,1,120)
    x[:120]*=fade
    x[-120:]*=fade[::-1]
    level=np.sqrt(np.mean(x*x))
    return x*min(.92/np.max(np.abs(x)),np.clip(.092/max(level,.00001),.5,2.0))
