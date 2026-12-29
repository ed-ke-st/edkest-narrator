"""Feed synthetic audio through the real CLI and intercept before MLX loads."""
from pathlib import Path
import tempfile, os, sys
from unittest.mock import patch
import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'engine'))
with tempfile.TemporaryDirectory() as work:
    os.environ['EDKEST_HOME']=str(Path(work)/'New account')
    import cli
    import narrator as n
    import render
    folder=Path(work)
    wave=folder/'sample voice.wav'
    n.write_wav(wave,[.1*np.sin(np.arange(n.RATE*4)*.03)])
    transcript=folder/'voice.txt'
    transcript.write_text('Some reference words.',encoding='utf8')
    chapters=[folder/'01.txt',folder/'02.txt']
    for chapter in chapters:
        chapter.write_text('Проверка.\n\n'+'One sentence. '*40,encoding='utf8')
    argv=['cli.py','--lang','ru','--voice',str(wave),'--transcript',str(transcript),*map(str,chapters)]
    with patch.object(sys,'argv',argv),patch.object(render,'execute') as start:
        cli.main()
        task=start.call_args.args[0]
    render.validate(task)
    assert task['mode']=='book' and task['lang']=='ru' and len(task['texts'])==2
    assert (n.ROOT/'Voices'/(task['voice']+'.wav')).exists()
    for text in task['texts']:
        parts=list(render.passages(text,.65))
        assert ' '.join(s for s,_ in parts)==n.clean(text)
        assert all(len(s)<=280 for s,_ in parts)
    for k,bad in [('voice','../escape'),('texts',['']),('lang','xx'),('take',0),('pace',2),('pause',-1)]:
        try:
            render.validate(dict(task,**{k:bad}))
        except ValueError:
            continue
        raise AssertionError(k)
    print('CLI conversion, text preservation and invalid input tests passed.')
