"""One private job per process. Speech and files stay on the Mac."""
import sys, json, os, re, fcntl, tempfile, wave, contextlib, signal
from pathlib import Path
import numpy as np
import narrator as n
LOCAL = n.ROOT
OUT = LOCAL / "Takes"
CACHE = LOCAL/"Passages"

def report(**info):
    print(json.dumps(info,ensure_ascii=False),flush=True)

def validate(job):
    if job['lang'] not in n.LANG or job['mode'] not in ('preview','chapter','book','passage'):
        raise ValueError('Unsupported language or mode.')
    for k,lo,hi in [('pace',.75,1.25),('pause',0,2),('take',1,99)]:
        if not lo<=job[k]<=hi: raise ValueError(f'Check {k}.')
    if not re.fullmatch(r'[a-z0-9-]{1,60}',job['voice']): raise ValueError('Invalid voice.')
    if not job['transcript'].strip(): raise ValueError('Transcribe your reference before generating.')
    if not isinstance(job['texts'],list) or not 1<=len(job['texts'])<=99 or any(not isinstance(t,str) or not t.strip() for t in job['texts']):
        raise ValueError('Fill in or remove empty chapters.')
    if sum(map(len,job['texts']))>400000: raise ValueError('Split this project into shorter books.')
    if 'assignments' in job and len(job['assignments']) != len(job['texts']):
        raise ValueError('Voice assignments must match the chapters.')

def passages(text,gap):
    for i, paragraph in enumerate(n.marked_paragraphs(text)):
        for text, cue in paragraph:
            for j, part in enumerate(n.split_text(text)):
                yield part, .16 if j else cue if cue is not None else .14 if not i else gap

def plan(text):
    return [dict(text=part, occurrence=occurrence)
            for part, _, occurrence, _ in n.assigned_passages(passages(text, 0), [])]

def chapter_assignments(text, rules, previous):
    if rules and previous is not None:
        return n.rebase_assignments(passages(previous, 0), passages(text, 0), rules)
    return rules

def run(job, factory=n.Reader):
    validate(job)
    n.CACHE.mkdir(exist_ok=True,parents=True,mode=0o700)
    CACHE.mkdir(parents=True,exist_ok=True)
    OUT.mkdir(exist_ok=True,parents=True)
    code=job['lang']
    assignments=job.get('assignments', [[] for _ in job['texts']])
    sources=job.get('previousTexts', [None for _ in job['texts']])
    if len(sources) != len(job['texts']):
        raise ValueError('Previous texts must match the chapters.')
    assignments=[chapter_assignments(text, rules, previous)
                 for text, rules, previous in zip(job['texts'], assignments, sources)]
    chapters=[list(n.assigned_passages(passages(t,job['pause']), rules, job.get('preview')))
              for t, rules in zip(job['texts'], assignments)]
    single = job['mode'] == 'passage'
    if single:
        index = job.get('onlyIndex')
        if len(chapters) != 1 or type(index) is not int or not 0 <= index < len(chapters[0]):
            raise ValueError('Choose a passage in this chapter.')
        chapters = [[chapters[0][index]]]
    references={}
    for lines in chapters:
        for _, _, _, assignment in lines:
            voice=assignment['voice'] if assignment else job['voice']
            if voice in references:
                continue
            if not re.fullmatch(r'[a-z0-9-]{1,60}',voice):
                raise ValueError('Invalid voice.')
            sample=LOCAL/'Voices'/(voice+'.wav')
            x=n.read_wav(sample)
            if not 3<=len(x)/n.RATE<=30.05 or np.max(np.abs(x))<.01:
                raise ValueError('Record a clear sample between 3 and 30 seconds.')
            transcript=n.clean(job['transcript'] if voice==job['voice'] else job.get('transcripts', {}).get(voice, ''))
            if not transcript:
                raise ValueError('Transcribe each assigned voice before generating.')
            ref=n.digest(n.REV,'studio-v1',sample.read_bytes(),transcript,code,job['take'])
            references[voice]=(ref, sample, transcript)
    if not all(chapters):
        raise ValueError('Add words to read alongside the markers.')
    reader=None
    total=sum(map(len,chapters))
    count=0
    label={'passage':'Passage','preview':'Preview','chapter':'Chapter','book':'Full'}[job['mode']]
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
                for text,pause,_,assignment in lines:
                    voice=assignment['voice'] if assignment else job['voice']
                    ref, sample, transcript=references[voice]
                    key=n.digest(ref,text)
                    path=CACHE/(key+'.wav')
                    x=None
                    if path.exists():
                        try: x=n.read_wav(path)
                        except (wave.Error, EOFError, ValueError): pass
                    report(done=count,total=total,message=('Reusing a saved passage' if x is not None else 'Reading')+f' · {count+1} / {total}')
                    if x is None:
                        if reader is None:
                            reader=factory(sample,transcript)
                        else:
                            reader.ref, reader.script=sample, transcript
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
                    if not single:
                        w.writeframes(bytes(2*round(n.RATE*pause*job['pace'])))
                    w.writeframes((x*32767).round().astype('<i2').tobytes())
                if not single:
                    w.writeframes(bytes(2*round(n.RATE*.55)))
            track=folder/f'{i:02}.wav'
            if job['pace']==1: raw.replace(track)
            else:
                n.ffmpeg('-i',raw,'-af',f"atempo={job['pace']}",track)
                raw.unlink()
            tracks.append(track)
        report(done=count,total=total,message='Exporting audio')
        if single:
            destination = Path(job['destination'])
            if destination.suffix.lower() not in ('.wav', '.mp3'):
                raise ValueError('Export to a WAV or MP3 file.')
            with tempfile.TemporaryDirectory(dir=destination.parent, prefix='.narrator-') as temp:
                output = Path(temp) / ('passage' + destination.suffix.lower())
                if output.suffix == '.wav':
                    n.ffmpeg('-i', tracks[0], '-c:a', 'pcm_s16le', output)
                else:
                    n.ffmpeg('-i', tracks[0], '-c:a', 'libmp3lame', '-b:a', '128k',
                             '-metadata', 'comment='+n.LABEL[code], output)
                output.replace(destination)
            report(result='exported')
            return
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
        script=job['preview']['text'] if 'preview' in job else '\n\n'.join(job['texts'])
        (folder/'Script.txt').write_text(script,encoding='utf8')
        meta={k:v for k,v in job.items() if k not in ('texts','transcript','transcripts','assignments','preview','previousTexts')}
        if any(assignments):
            meta['passageVoices']=[[item['voice'] if item else job['voice'] for _,_,_,item in lines]
                                   for lines in chapters]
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
    def stop(signum, frame):
        # Unwind TemporaryDirectory on Studio's stop signal, preserving the passage cache.
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, stop)
    try:
        if sys.argv[1:] == ['--plan']:
            request=json.load(sys.stdin)
            if isinstance(request, str):
                report(passages=plan(request))
            else:
                text=request['text']
                rules=chapter_assignments(text, request['assignments'], request.get('previousText'))
                report(passages=plan(text), assignments=rules)
        else:
            execute(json.load(sys.stdin))
    except Exception as e:
        report(error=str(e) or type(e).__name__)
        sys.exit(1)
