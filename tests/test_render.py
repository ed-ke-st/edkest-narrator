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
        def __init__(self,*args):pass
        def __call__(self,code,text,seed):
            calls.append(text)
            return (.15*np.sin(np.arange(int(r.n.RATE*2))*2*np.pi*330/r.n.RATE)).astype('float32')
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
    print('Export and caching tests passed')
