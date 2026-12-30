"""EdKest Narrator • private, resumable author readings for Apple silicon."""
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

def rebase_assignments(before, after, assignments):
    """Keep the speaker on a rewritten line and follow unchanged lines past insertions."""
    def keys(atoms):
        return [(text, occurrence) for text, _, occurrence, _ in assigned_passages(atoms, [])]

    old, new = keys(before), keys(after)
    positions = {}
    start = 0
    while start < min(len(old), len(new)) and old[start][0] == new[start][0]:
        positions[start] = start
        start += 1
    end_old, end_new = len(old), len(new)
    while end_old > start and end_new > start and old[end_old-1][0] == new[end_new-1][0]:
        end_old -= 1
        end_new -= 1
        positions[end_old] = end_new
    if end_old == end_new:
        positions.update((i, i) for i in range(start, end_old))
    else:
        # A split or merge is ambiguous. Retain the unchanged lines in the edited region.
        remaining = {key: i for i, key in enumerate(new[start:end_new], start)}
        for i in range(start, end_old):
            if old[i] in remaining:
                positions[i] = remaining[old[i]]
    indices = {key: i for i, key in enumerate(old)}
    result = []
    for rule in assignments:
        i = indices.get((rule["text"], rule["occurrence"]))
        if i in positions:
            text, occurrence = new[positions[i]]
            updated = dict(rule, text=text, occurrence=occurrence)
            if rule["text"] != text and "variant" in updated:
                updated["variant"] = 0
            result.append(updated)
    return result

def assigned_passages(atoms, assignments, preview=None):
    """Match within one chapter. A preview keeps the voices of the original passages."""
    overrides = {(item["text"], item["occurrence"]): item for item in assignments}
    occurrences = {}
    offset = 0
    first_gap = None
    if preview is not None:
        prefix = preview["prefix"]
        start = len(clean(prefix)) + int(bool(prefix.strip()) and prefix[-1].isspace())
        end = start + len(clean(preview["text"]))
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

def paragraphs(path):
    return [clean(t) for t in re.split(r"\n\s*\n",path.read_text(encoding="utf-8-sig")) if clean(t)]

def chapter(path, last=False):
    paras=paragraphs(path)
    if not paras:
        raise ValueError(f"Empty chapter {path}")
    # Separate the opening title and byline, and let the last punch line breathe.
    atoms=[]
    for i,p in enumerate(paras):
        for j,s in enumerate(split_text(p)):
            gap=.20 if j else .42
            if i==1 and j==0: gap=.70
            if last and i==len(paras)-1 and j==0: gap=1.15
            if atoms and gap==.42 and len(atoms[-1][0])<78 and len(s)+len(atoms[-1][0])<240:
                old,pause=atoms.pop()
                atoms.append((old+" "+s,pause))
            else:
                atoms.append((s,gap))
    assert " ".join(s for s,_ in atoms)==" ".join(paras)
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
