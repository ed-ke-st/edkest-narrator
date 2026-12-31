"""Model-free test. Run with the narrator Python environment."""
from pathlib import Path
import tempfile
import numpy as np
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'engine'))
import render as r
with tempfile.TemporaryDirectory() as d:
    base=Path(d)
    r.LOCAL=base
    r.OUT=base/'output'
    r.CACHE=base/'clips'
    r.n.CACHE=base/'.cache'
    (base/'Voices').mkdir()
    r.n.write_wav(base/'Voices'/'fake.wav',[.25*np.sin(np.arange(r.n.RATE*5)*.1)])
    calls=[]
    class Tone:
        def __init__(self,ref,script):
            self.ref,self.script=ref,script
        def __call__(self,code,text,seed):
            calls.append(text)
            pitch=440 if self.script=='other' else 330
            return (.15*np.sin(np.arange(int(r.n.RATE*2))*2*np.pi*pitch/r.n.RATE)).astype('float32')
    task=dict(title='Testing',lang='ru',mode='book',texts=['Hello there.\n\nAnother line.','Привет.'],voice='fake',transcript='test',pace=1,pause=.45,take=1)
    lengths=[]
    for i,rate in enumerate([1,1.25,.75]):
        task.update(id=str(1800000000000+i),pace=rate)
        r.run(task,Tone)
        folder=next(r.OUT.glob(task['id']+'*'))
        lengths.append(len(r.n.read_wav(folder/'Reading.wav')))
        assert (folder/'Reading.mp3').is_file() and (folder/'02.wav').exists()
        r.n.ffmpeg('-i',folder/'Reading.mp3','-map','0:a','-f','null','-')
    assert lengths[1]<lengths[0]<lengths[2] and len(calls)==3
    task.update(mode='preview',id='1800000000004',take=2,texts=['Привет.'])
    r.run(task,Tone)
    assert len(calls)==4
    (base/'Voices'/'other.wav').write_bytes((base/'Voices'/'fake.wav').read_bytes())
    line='Repeat this.'
    chapter=line+'\n\n'+line
    assert r.plan(chapter)==[dict(text=line,occurrence=i) for i in range(2)]
    task.update(mode='book',id='1800000000005',pace=1,texts=[chapter,line],assignments=[[],[]])
    r.run(task,Tone)
    assert len(calls)==5
    task.update(id='1800000000006',transcripts={'other':'other'},
                assignments=[[dict(text=line,occurrence=1,voice='other')],[]])
    r.run(task,Tone)
    assert len(calls)==6
    folder=next(r.OUT.glob(task['id']+'*'))
    first=r.n.read_wav(folder/'01.wav')
    assert not np.array_equal(first[3360:51360],first[62160:110160])
    task.update(mode='preview',id='1800000000007',texts=[chapter],assignments=task['assignments'][:1],
                preview=dict(text=line,prefix=line+'\n\n'))
    r.run(task,Tone)
    folder=next(r.OUT.glob(task['id']+'*'))
    np.testing.assert_allclose(r.n.read_wav(folder/'Reading.wav')[3360:51360],first[62160:110160],atol=1/32768)
    assert len(calls)==6
    task.pop('preview')
    task.update(mode='chapter',id='1800000000008',previousTexts=[chapter],texts=[line+'\n\nEdited line.'])
    r.run(task,Tone)
    folder=next(r.OUT.glob(task['id']+'*'))
    assert r.json.loads((folder/'Take.json').read_text())['passageVoices']==[['fake','other']]
    assert len(calls)==7
    marked = "Привет. [[pause:0.5]] Привет."
    assert list(r.passages(marked, .2)) == [("Привет.", .14), ("Привет.", .5)]
    assert list(r.passages("First.\n\n[[pause:1]]\n\nLast.", .2)) == [("First.", .14), ("Last.", 1)]
    parts = list(r.passages("Hello[[pause:0.5]]world.", .2))
    preview = dict(prefix="Hello", text="[[pause:0.5]]world.")
    assert list(r.n.assigned_passages(parts, [], preview))[0][0] == "world."
    assert r.plan(marked)[1]["occurrence"] == 1
    assert r.plan("[ordinary] [[note]]")[0]["text"] == "[ordinary] [[note]]"
    for invalid in ("[[pause:2]]", "[[pause:1]", "[[stress:word]]"):
        try:
            r.plan("Hello " + invalid)
        except ValueError as error:
            assert "Check the marker" in str(error)
        else:
            raise AssertionError(invalid)
    # Export only the second occurrence, even with an uncached neighbor.
    task.update(mode='passage',id='1800000000009',texts=[chapter+'\n\nUnfinished.'],
                previousTexts=[None],onlyIndex=1,destination=str(base/'single.wav'))
    history = set(r.OUT.iterdir())
    r.run(task,Tone)
    assert len(calls)==7 and set(r.OUT.iterdir())==history
    np.testing.assert_allclose(r.n.read_wav(base/'single.wav'),first[62160:110160],atol=1/32768)
    task.update(destination=str(base/'single.mp3'),pace=1.25,take=99)
    r.run(task,Tone)
    assert calls[7:]==[line] and set(r.OUT.iterdir())==history
    r.n.ffmpeg('-i',base/'single.mp3','-map','0:a','-f','null','-')
    print('Export and caching tests passed')
