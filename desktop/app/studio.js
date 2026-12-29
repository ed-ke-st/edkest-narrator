'use strict'
const api=window.studio, $=id=>document.getElementById(id)
const icons={clock:'M12 7v5l3 2 M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0',folder:'M2 7V5h7l3 3h10v12H2z M2 11h20',plus:'M5 12h14 M12 5v14',play:'M7 4l12 8-12 8z',pause:'M8 5v14 M16 5v14',file:'M5 3h9l5 5v13H5z M13 3v6h6 M8 13h8 M8 17h6',wave:'M3 10v4 M7.5 6v12 M12 3v18 M16.5 8v8 M21 10v4',up:'M12 16V3 M7 8l5-5 5 5 M4 15v5h16v-5'}
function icon(name){return '<svg viewBox="0 0 24 24"><path d="'+icons[name]+'"/></svg>'}
document.querySelectorAll('i[data-icon]').forEach(x=>x.innerHTML=icon(x.dataset.icon))
let data,scope='chapter',busy=false,current,saveQueue=Promise.resolve(),version=0
let stream,recorder,context,buffer,editing,refSerial=0,frame,alertTimer
const ref=new Audio()
const project=()=>data.projects[data.current]
const texts=()=>project().scripts[project().lang]
const sample=()=>data.voices.find(x=>x.id===project().voice)
const assignments=()=>project().assignments?.[project().lang]||[]
const seconds=s=>Math.floor(s/60)+':'+String(Math.floor(s%60)).padStart(2,'0')
function problem(e){
  const msg=String(e.message||e).replace(/^Error invoking remote method '[^']+': Error: /,'')
  if($('sample').open){$('warning').textContent=msg;return}
  $('alert').hidden=false;$('alert').textContent=msg
  clearTimeout(alertTimer);alertTimer=setTimeout(()=>$('alert').hidden=true,12000)
}
window.onunhandledrejection=e=>problem(e.reason)
$('alert').onclick=()=>$('alert').hidden=true
function save(){
  const v=++version,copy=structuredClone(data)
  $('saved').textContent='Saving…'
  saveQueue=saveQueue.then(()=>api.save(copy)).then(()=>{
    if(v===version)$('saved').textContent='Saved locally'
  }).catch(e=>{$('saved').textContent='Save failed';problem(e)})
  return saveQueue
}
function options(id,items,index){
  const el=$(id)
  el.replaceChildren(...items.map((s,i)=>new Option(s,i)))
  el.selectedIndex=index
}
function nav(){
  $('chapters').replaceChildren(...texts().map((t,i)=>{
    const b=document.createElement('button')
    const name=t.trim().split(/\n/)[0].replace(/\.$/,'')||'Untitled chapter'
    const title=name
    const a=document.createElement('b'),span=document.createElement('span')
    a.textContent=String(i+1).padStart(2,'0');span.textContent=title
    b.append(a,span);b.title=title
    if(i===project().index)b.className='active'
    b.onclick=()=>{project().index=i;draw();save()}
    return b
  }))
  $('remove').hidden=texts().length<2
}
function count(){
  const el=$('script'),words=el.value.trim().split(/\s+/).filter(Boolean).length
  $('stats').textContent=words+' words · ~'+seconds(words*60/(145*project().pace))
  const n=el.selectionEnd-el.selectionStart
  $('selected').textContent=n?n+' characters selected':'Select text to preview'
  $('preview').querySelector('span').textContent=n?'Preview selection':'Preview passage'
}
function controls(){
  for(const key of ['pace','pause']){
    const el=$(key);el.value=project()[key]
    el.style.setProperty('--pct',(el.value-el.min)/(el.max-el.min)*100+'%')
    $(key+'Value').textContent=Number(el.value).toFixed(2)+(key==='pace'?'×':' s')
  }
  $('take').textContent=project().take
  $('minus').disabled=project().take<=1;$('plus').disabled=project().take>=99
  count()
}
function draw(){
  const p=project()
  options('project',data.projects.map(x=>x.title||'Untitled'),data.current)
  document.querySelectorAll('[data-lang]').forEach(el=>el.classList.toggle('active',p.lang===el.dataset.lang))
  p.index=Math.min(p.index,texts().length-1)
  $('title').value=p.title
  $('script').value=texts()[p.index];$('script').scrollTop=0
  $('script').lang=p.lang
  $('script').setSelectionRange(0,0)
  nav();controls()
  $('chapters').querySelector('.active')?.scrollIntoView({block:'nearest'})
  if(!sample()&&data.voices.length)p.voice=data.voices[0].id
  const empty=!sample()
  $('voice').disabled=$('edit').disabled=$('play').disabled=empty
  $('first').hidden=!empty
  $('wavebox').hidden=empty
  if(empty){
    ref.pause()
    options('voice',['Add your first voice'],0)
    setStatus('Start with your voice','Record or import a 3–30 second sample')
    return
  }
  if(!busy&&!current)setStatus('Ready to read','Qwen3-TTS · Local generation')
  options('voice',data.voices.map(x=>x.name),data.voices.indexOf(sample()))
  drawSample()
}
$('project').onchange=e=>{data.current=Number(e.target.value);draw();save()}
$('title').oninput=e=>{
  project().title=e.target.value
  $('project').selectedOptions[0].textContent=project().title||'Untitled';save()
}
$('new').onclick=()=>{
  data.projects.push({title:'Untitled project',scripts:{en:[''],ru:['']},voice:project().voice,lang:project().lang,index:0,pace:1,pause:.45,take:1})
  data.current=data.projects.length-1;draw();$('title').select();save()
}
document.querySelectorAll('[data-lang]').forEach(el=>el.onclick=()=>{
  project().lang=el.dataset.lang;draw();save()
})
$('add').onclick=()=>{
  if(texts().length>=99)return problem('This project has 99 chapters.')
  texts().push('');project().index=texts().length-1;draw();$('script').focus();save()
}
$('remove').onclick=()=>{
  if(texts().length>1&&confirm('Remove this chapter from the Studio draft?')){
    assignments().splice(project().index,1)
    project().previousTexts?.[project().lang]?.splice(project().index,1)
    texts().splice(project().index,1);draw();save()
  }
}
$('import').onclick=()=>$('textFile').click()
$('textFile').onchange=async e=>{
  const files=[...e.target.files];e.target.value=''
  if(!files.length)return
  if(files.length+texts().length>99||files.some(f=>f.size>1000000))return problem('Import smaller plain text files or fewer chapters.')
  const p=project(),list=texts()
  const chapters=await Promise.all(files.map(f=>f.text()))
  if(chapters.some(t=>!t.trim()))return problem('One of these files is empty.')
  if(list.length===1&&!list[0]){
    list.pop()
    p.assignments?.[p.lang]?.splice(0,1)
    p.previousTexts?.[p.lang]?.splice(0,1)
  }
  p.index=list.length;list.push(...chapters);draw();save()
}
$('script').oninput=e=>{
  const p=project(),index=p.index
  if(assignments()[index]?.length){
    const sources=(p.previousTexts??={})[p.lang]??=[]
    sources[index]??=texts()[index]
  }
  texts()[index]=e.target.value;nav();count();save()
}
$('passages').onclick=async()=>{
  const p=project(),index=p.index,lang=p.lang,text=texts()[index]
  if(!text.trim())return problem('Add some text to this chapter first.')
  if(!sample())return problem('Add a voice sample first.')
  const previousText=p.previousTexts?.[lang]?.[index]
  const result=await api.plan({text,previousText,assignments:assignments()[index]||[]})
  if(project()!==p||p.index!==index||p.lang!==lang||texts()[index]!==text)return
  const rules=result.assignments
  if(previousText!=null){
    assignments()[index]=rules
    p.previousTexts[lang][index]=null
    save()
  }
  const rows=result.passages.map(({text,occurrence},i)=>{
    const row=document.createElement('label')
    const select=document.createElement('select')
    select.setAttribute('aria-label','Voice for passage '+(i+1))
    select.append(new Option('Default · '+sample().name,''))
    for(const voice of data.voices)select.append(new Option(voice.name,voice.id))
    const match=rule=>rule.text===text&&rule.occurrence===occurrence
    select.value=rules.find(match)?.voice||''
    select.onchange=()=>{
      const chapters=(p.assignments??={})[lang]??=[]
      const next=(chapters[index]||[]).filter(rule=>!match(rule))
      if(select.value)next.push({text,occurrence,voice:select.value})
      chapters[index]=next
      save()
    }
    row.append(text,select)
    return row
  })
  $('passageList').replaceChildren(...rows)
  $('passageVoices').showModal()
}
document.addEventListener('selectionchange',()=>{if(data)count()})
for(const k of ['pause','pace'])$(k).oninput=e=>{project()[k]=Number(e.target.value);controls();save()}
$('reset').onclick=()=>{Object.assign(project(),{pace:1,pause:.45,take:1});controls();save()}
for(const id of ['plus','minus'])$(id).onclick=()=>{project().take+=id==='plus'?1:-1;controls();save()}
function setAudio(el,file){
  el.pause()
  if(el.src)URL.revokeObjectURL(el.src)
  el.src=URL.createObjectURL(file)
}
function wave(el,x){
  const ctx=el.getContext('2d'),h=el.height,w=el.width
  ctx.clearRect(0,0,w,h);ctx.fillStyle='#bd461d'
  const step=Math.max(1,Math.floor(x.length/(w/6)))
  for(let i=0;i<w/6;i++){
    let max=0
    for(let j=i*step;j<(i+1)*step;j++)max=Math.max(max,Math.abs(x[j]||0))
    const y=Math.min(.48,Math.max(.018,max*.85))*h
    ctx.fillRect(i*6,h/2-y,3,2*y)
  }
}
async function decode(blob){
  const ac=new OfflineAudioContext(1,24000,24000)
  return ac.decodeAudioData(await blob.arrayBuffer())
}
async function drawSample(){
  const s=++refSerial
  const blob=new Blob([await api.voice(sample().id)],{type:'audio/wav'})
  const audio=await decode(blob)
  if(s!==refSerial)return
  setAudio(ref,blob)
  $('length').textContent=audio.duration.toFixed(1)+'s'
  wave($('wave'),audio.getChannelData(0))
}
$('voice').onchange=e=>{project().voice=data.voices[Number(e.target.value)].id;drawSample();save()}
$('play').onclick=()=>{if(ref.paused){$('player').pause();return ref.play()}ref.pause()}
ref.onplay=()=>$('play').firstChild.innerHTML=icon('pause')
ref.onpause=()=>$('play').firstChild.innerHTML=icon('play')
$('player').onplay=()=>ref.pause()
function wav(audio){
  const rate=24000,len=audio.length
  const a=new ArrayBuffer(44+len*2),d=new DataView(a)
  function str(offset,s){for(let i=0;i<s.length;i++)d.setUint8(offset+i,s.charCodeAt(i))}
  str(0,'RIFF');d.setUint32(4,a.byteLength-8,true);str(8,'WAVEfmt ');d.setUint32(16,16,true)
  d.setUint16(20,1,true);d.setUint16(22,1,true);d.setUint32(24,rate,true);d.setUint32(28,rate*2,true)
  d.setUint16(32,2,true);d.setUint16(34,16,true);str(36,'data');d.setUint32(40,len*2,true)
  let peak=0
  const channels=Array.from({length:audio.numberOfChannels},(_,i)=>audio.getChannelData(i))
  for(let i=0;i<len;i++){
    const v=channels.reduce((sum,c)=>sum+c[i],0)/channels.length
    peak=Math.max(peak,Math.abs(v))
    d.setInt16(44+2*i,Math.min(1,Math.max(-1,v))*32767,true)
  }
  if(peak<.01)throw Error('The sample is too quiet. Check your input device.')
  return new Uint8Array(a)
}
async function review(blob){
  const audio=await decode(blob)
  if(audio.duration<3||audio.duration>30.05)throw Error('Choose a recording between 3 and 30 seconds.')
  buffer=wav(audio)
  setAudio($('audition'),new Blob([buffer],{type:'audio/wav'}))
  $('audition').hidden=false;$('saveVoice').disabled=false
  $('warning').textContent=''
}
function modal(mode){
  ref.pause();$('player').pause();buffer=null;editing=mode==='edit'
  $('guide').textContent=mode==='record'?'Read the words below naturally. Aim for 10–15 seconds in a quiet room.':'Use your own voice or one you have permission to reproduce. Match the transcript to the recording exactly.'
  $('modalTitle').textContent=editing?'Voice details':mode==='record'?'Record a sample':'Import a sample'
  $('sampleName').value=editing?sample().name:'Voice '+String(data.voices.length+1).padStart(2,'0')
  $('transcript').value=editing?sample().text:mode==='record'?(project().lang==='ru'
    ?'Сегодня утром я открыл окно и услышал, как во дворе кто-то играет на гитаре. Я поставил чайник и решил послушать ещё немного.'
    :'When I opened the window this morning, someone was playing guitar in the courtyard. I put the kettle on and stayed to listen for a while.') :''
  $('capture').hidden=mode!=='record';$('saveVoice').disabled=!editing
  $('warning').textContent='';$('audition').hidden=true
  $('sample').showModal()
}
$('record').onclick=()=>modal('record')
$('edit').onclick=async()=>{modal('edit');await review(new Blob([await api.voice(sample().id)],{type:'audio/wav'}))}
$('upload').onclick=()=>$('voiceFile').click()
$('voiceFile').onchange=async e=>{
  const file=e.target.files[0];e.target.value=''
  if(!file)return
  if(file.size>25000000)return problem('Choose a clip under 25 MB.')
  modal('import');await review(file)
}
function release(){
  cancelAnimationFrame(frame);stream?.getTracks().forEach(t=>t.stop());stream=null
  context?.close();context=null
  $('meter').hidden=true;$('capture').disabled=false
  $('capture').innerHTML='<span class="dot"></span>Start recording'
}
$('capture').onclick=async()=>{
  if(recorder?.state==='recording'){recorder.stop();return}
  $('capture').disabled=true;$('warning').textContent=''
  try{
    if(!await api.permission())throw Error('Allow microphone access in System Settings → Privacy & Security, then restart Studio.')
    if(!$('sample').open)return
    stream=await navigator.mediaDevices.getUserMedia({audio:{echoCancellation:false,noiseSuppression:false,autoGainControl:false,channelCount:1}})
    if(!$('sample').open){release();return}
    $('audition').pause();$('audition').hidden=true;$('saveVoice').disabled=true;buffer=null
    context=new AudioContext()
    const analyser=context.createAnalyser(),samples=new Float32Array(2048)
    context.createMediaStreamSource(stream).connect(analyser)
    const chunks=[],rec=new MediaRecorder(stream)
    recorder=rec
    rec.ondataavailable=e=>chunks.push(e.data)
    rec.onstop=async()=>{
      if(rec!==recorder)return
      release();recorder=null
      if($('sample').open)await review(new Blob(chunks,{type:rec.mimeType}))
    }
    rec.onerror=e=>{release();problem(e.error)}
    rec.start()
    $('capture').disabled=false;$('meter').hidden=false
    const start=performance.now()
    const limit=setTimeout(()=>{if(rec.state==='recording')rec.stop()},29600)
    rec.addEventListener('stop',()=>clearTimeout(limit))
    const tick=()=>{
      if(rec.state!=='recording')return
      const t=(performance.now()-start)/1000
      $('capture').textContent='■  Stop  ·  '+t.toFixed(1)+' s'
      analyser.getFloatTimeDomainData(samples);wave($('meter'),samples)
      if(t>=29.6)rec.stop()
      else frame=requestAnimationFrame(tick)
    }
    tick()
  }catch(e){release();problem(e)}
}
$('sample').onclose=()=>{
  if(recorder?.state==='recording')recorder.stop()
  recorder=null;release();$('audition').pause();buffer=null
}
$('sampleForm').onsubmit=async e=>{
  e.preventDefault()
  const name=$('sampleName').value.trim(),text=$('transcript').value.trim()
  if(!text||!name||(!editing&&!buffer))return problem('Provide a name, recording and transcript.')
  $('saveVoice').disabled=true
  try{
    if(editing)Object.assign(sample(),{name,text})
    else{
      const id=await api.record(buffer)
      data.voices.push({id,name,text});project().voice=id
    }
    await save();$('sample').close();draw()
  }finally{$('saveVoice').disabled=false}
}
document.querySelectorAll('.close').forEach(el=>el.onclick=()=>el.closest('dialog').close())
$('folder').onclick=()=>api.reveal()
$('scope').onclick=()=>$('ranges').hidden=!$('ranges').hidden
document.addEventListener('click',e=>{if(e.target!==$('scope'))$('ranges').hidden=true})
document.querySelectorAll('[data-scope]').forEach(el=>el.onclick=()=>{
  scope=el.dataset.scope;$('generate').lastChild.textContent=scope==='chapter'?'Generate chapter':'Generate project'
})
function setStatus(a,b){$('statusText').textContent=a;$('detail').textContent=b}
function running(on){
  busy=on
  for(const id of ['generate','scope','preview','openHistory'])$(id).disabled=on
  $('progress').hidden=$('stop').hidden=!on
  $('export').hidden=$('show').hidden=$('player').hidden=on||!current
}
api.onProgress(p=>{
  if(!busy)return
  $('statusText').textContent=p.message
  if(p.total){$('progress').max=p.total;$('progress').value=p.done}
})
async function loadTake(t){
  if(!t)return
  const blob=new Blob([await api.listen(t.folder)],{type:'audio/mpeg'})
  current=t.folder;setAudio($('player'),blob)
  setStatus(t.title||'Untitled',t.lang.toUpperCase()+' · '+t.mode+' · Take '+t.take+' · '+seconds(t.seconds))
  running(false)
}
async function generate(mode){
  if(busy)return
  if(!sample())return modal('record')
  const p=project(),el=$('script')
  let lines=mode==='book'?texts():[el.value]
  const rules=mode==='book'?lines.map((_,i)=>assignments()[i]||[]):[assignments()[p.index]||[]]
  let preview
  if(mode==='preview'){
    const selected=el.value.slice(el.selectionStart,el.selectionEnd).trim()
    const first=el.value.trim().split(/\n\s*\n/)[0]
    const text=selected||first.slice(0,280).replace(/\s+\S*$/g,m=>first.length>280?'':m)
    if(text.length>900)return problem('Choose a shorter preview of up to 900 characters.')
    if(rules[0].length)preview={text,prefix:selected?el.value.slice(0,el.selectionStart)+el.value.slice(el.selectionStart,el.selectionEnd).match(/^\s*/)[0]:''}
    else lines=[text]
  }
  if(lines.some(t=>!t.trim()))return problem('Please enter text for each chapter you want to generate.')
  const spec={lang:p.lang,title:p.title,mode,texts:lines,voice:p.voice,transcript:sample().text,pace:p.pace,pause:p.pause,take:p.take}
  if(rules.some(list=>list.length)){
    spec.assignments=rules
    const sources=p.previousTexts?.[p.lang]||[]
    spec.previousTexts=mode==='book'?lines.map((_,i)=>sources[i]??null):[sources[p.index]??null]
    const assigned=new Set(rules.flat().map(rule=>rule.voice))
    spec.transcripts=Object.fromEntries(data.voices.filter(voice=>assigned.has(voice.id)).map(voice=>[voice.id,voice.text]))
    if(preview)spec.preview=preview
  }
  $('player').pause();ref.pause();current=null;running(true)
  $('progress').removeAttribute('value')
  setStatus('Preparing the local voice…',p.title+' · '+p.lang.toUpperCase()+' · '+mode)
  try{
    const folder=await api.start(spec)
    if(!folder){setStatus('Reading stopped','Completed passages are saved');return}
    await loadTake((await api.history()).find(x=>x.folder===folder))
  }catch(e){setStatus('Reading interrupted','Check the message and try again');problem(e)}
  finally{running(false)}
}
$('preview').onclick=()=>generate('preview')
$('generate').onclick=()=>generate(scope)
$('stop').onclick=()=>api.stop()
$('show').onclick=()=>api.reveal(current)
$('export').onclick=()=>$('formats').showModal()
document.querySelectorAll('[data-format]').forEach(el=>el.onclick=()=>{$('formats').close();return api.exportFile(current,el.dataset.format)})
$('openHistory').onclick=async()=>{
  const list=await api.history()
  $('list').textContent=list.length?'':'Your finished previews and readings will appear here.'
  for(const t of list){
    const b=document.createElement('button'),sub=document.createElement('small')
    b.textContent=t.title||'Untitled'
    sub.textContent=[t.lang.toUpperCase(),t.mode,'Take '+t.take,seconds(t.seconds),new Date(Number(t.id)).toLocaleString()].join('  ·  ')
    b.append(sub);b.onclick=()=>{$('history').close();return loadTake(t)}
    $('list').append(b)
  }
  $('history').showModal()
}
api.init().then(s=>{data=s;draw()})
