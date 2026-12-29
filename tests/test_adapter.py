"""Check both client settings paths with a stand-in for MLX Audio."""
import inspect
from pathlib import Path
import sys
from types import SimpleNamespace
import numpy as np
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'engine'))
import narrator

seen=[]
def model(text,ref_audio,ref_text,lang_code,temperature,top_p=1.0,top_k=50,repetition_penalty=1.5,max_tokens=1):
    seen.append((text,ref_audio,ref_text,lang_code,temperature,top_p,top_k,repetition_penalty,max_tokens))
    yield SimpleNamespace(audio=np.zeros(12000),sample_rate=24000)
reader=narrator.Reader('voice.wav','Reference')
reader.model=SimpleNamespace(generate=model)
reader.mx=SimpleNamespace(random=SimpleNamespace(seed=lambda _:None),float32=np.float32,clear_cache=lambda:None)
reader.params=inspect.signature(model).parameters
for settings in (None,dict(temperature=.6,top_p=.8,top_k=30,repetition_penalty=1.7)):
    assert len(reader('ru','Текст',42,settings))==12000
assert seen[0][:5]==('Текст','voice.wav','Reference','russian',.75)
assert seen[1][4:8]==(.6,.8,30,1.7)
assert seen[1][-1]>=160
print('Shared reader settings passed with a stand-in model.')
