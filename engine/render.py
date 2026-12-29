"""One private job per process. Speech and files stay on the Mac."""
import sys, json, os, re, fcntl, tempfile, wave, contextlib
from pathlib import Path
import numpy as np
import narrator as n
LOCAL = n.ROOT
OUT = LOCAL / "Takes"
CACHE = LOCAL/"Passages"

def report(**info):
    print(json.dumps(info,ensure_ascii=False),flush=True)

def validate(job):
    if job['lang'] not in n.LANG or job['mode'] not in ('preview','chapter','book'):
        raise ValueError('Unsupported language or mode.')
    for k,lo,hi in [('pace',.75,1.25),('pause',0,2),('take',1,99)]:
        if not lo<=job[k]<=hi: raise ValueError(f'Check {k}.')
    if not re.fullmatch(r'[a-z0-9-]{1,60}',job['voice']): raise ValueError('Invalid voice.')
    if not job['transcript'].strip(): raise ValueError('Transcribe your reference before generating.')
    if not isinstance(job['texts'],list) or not 1<=len(job['texts'])<=99 or any(not isinstance(t,str) or not t.strip() for t in job['texts']):
        raise ValueError('Fill in or remove empty chapters.')
    if sum(map(len,job['texts']))>400000: raise ValueError('Split this project into shorter books.')

def passages(text,gap):
    for i,para in enumerate(re.split(r'\n\s*\n',text.strip())):
        for j,part in enumerate(n.split_text(n.clean(para))):
            yield part, (.14 if not i and not j else (.16 if j else gap))

def run(job, factory=n.Reader):
    validate(job)
    n.CACHE.mkdir(exist_ok=True,parents=True,mode=0o700)
    CACHE.mkdir(parents=True,exist_ok=True)
    OUT.mkdir(exist_ok=True,parents=True)
    code=job['lang']
    sample=LOCAL/'Voices'/(job['voice']+'.wav')
    x=n.read_wav(sample)
    if not 3<=len(x)/n.RATE<=30.05 or np.max(np.abs(x))<.01:
        raise ValueError('Record a clear sample between 3 and 30 seconds.')
    transcript=n.clean(job['transcript'])
    ref=n.digest(n.REV,'studio-v1',sample.read_bytes(),transcript,code,job['take'])
    reader=factory(sample,transcript)
    chapters=[list(passages(t,job['pause'])) for t in job['texts']]
    total=sum(map(len,chapters))
    count=0
    label={'preview':'Preview','chapter':'Chapter','book':'Full'}[job['mode']]
    title=job['title'].strip()[:100] or 'Untitled'
    slug=re.sub(r'[^\w -]','',title,flags=re.UNICODE).strip()[:42] or 'Reading'
    dest=OUT/f"{job['id']}  {slug}  {code.upper()}  {label}"
    if not re.fullmatch('[0-9]{13}',job['id']): raise ValueError('Invalid job ID.')
    with tempfile.TemporaryDirectory(dir=OUT,prefix='.working-') as d:
        folder=Path(d)
        tracks=[]
        for i,lines in enumerate(chapters,1):
            raw=folder/'raw.wav'
            with wave.open(str(raw),'wb') as w:
                w.setparams((1,2,n.RATE,0,'NONE',''))
                for text,pause in lines:
                    key=n.digest(ref,text)
                    path=CACHE/(key+'.wav')
                    x=None
                    if path.exists():
                        try: x=n.read_wav(path)
                        except (wave.Error, EOFError, ValueError): pass
                    report(done=count,total=total,message=('Reusing a saved passage' if x is not None else 'Reading')+f' · {count+1} / {total}')
                    if x is None:
                        for attempt in range(3):
                            with contextlib.redirect_stdout(sys.stderr):
                                audio=reader(code,text,(int(key[:8],16)+attempt)%2**32)
                            try:
                                x=n.prepare(audio,text)
                                break
                            except ValueError:
                                if attempt==2: raise ValueError(f'Check the wording near “{text[:65]}” and try a different take.')
                        n.write_wav(path,[x])
                    count+=1
                    w.writeframes(bytes(2*round(n.RATE*pause*job['pace'])))
                    w.writeframes((x*32767).round().astype('<i2').tobytes())
                w.writeframes(bytes(2*round(n.RATE*.55)))
            track=folder/f'{i:02}.wav'
            if job['pace']==1: raw.replace(track)
            else:
                n.ffmpeg('-i',raw,'-af',f"atempo={job['pace']}",track)
                raw.unlink()
            tracks.append(track)
        report(done=count,total=total,message='Exporting audio')
        full=folder/'Reading.wav'
        if len(tracks)==1: tracks[0].replace(full)
        else:
            with wave.open(str(full),'wb') as w:
                w.setparams((1,2,n.RATE,0,'NONE',''))
                for track in tracks:
                    with wave.open(str(track),'rb') as r:
                        while block:=r.readframes(65536): w.writeframes(block)
        n.ffmpeg('-i',full,'-c:a','libmp3lame','-b:a','128k','-ar',n.RATE,
                 '-id3v2_version','3','-metadata','title='+title,
                 '-metadata','comment='+n.LABEL[code],folder/'Reading.mp3')
        (folder/'Script.txt').write_text('\n\n'.join(job['texts']),encoding='utf8')
        meta={k:v for k,v in job.items() if k not in ('texts','transcript')}
        with wave.open(str(full),'rb') as r: meta['seconds']=r.getnframes()/r.getframerate()
        (folder/'Take.json').write_text(json.dumps(meta,ensure_ascii=False,indent=2))
        folder.rename(dest)
    report(result=dest.name)

def execute(job):
    os.umask(0o077)
    LOCAL.mkdir(exist_ok=True, parents=True, mode=0o700)
    with (LOCAL/'running').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("Another narration is already running.") from None
        run(job)


if __name__ == "__main__":
    try:
        execute(json.load(sys.stdin))
    except Exception as e:
        report(error=str(e) or type(e).__name__)
        sys.exit(1)
