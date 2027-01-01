'use strict'
const api=window.studio, $=id=>document.getElementById(id)
const icons={clock:'M12 7v5l3 2 M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0',folder:'M2 7V5h7l3 3h10v12H2z M2 11h20',plus:'M5 12h14 M12 5v14',play:'M7 4l12 8-12 8z',pause:'M8 5v14 M16 5v14',prev:'M6 5v14 M18 6l-9 6 9 6z',next:'M18 5v14 M6 6l9 6-9 6z',file:'M5 3h9l5 5v13H5z M13 3v6h6 M8 13h8 M8 17h6',wave:'M3 10v4 M7.5 6v12 M12 3v18 M16.5 8v8 M21 10v4',up:'M12 16V3 M7 8l5-5 5 5 M4 15v5h16v-5',scissors:'M6 6l12 12 M6 18L18 6',trash:'M4 7h16 M10 11v6 M14 11v6 M6 7l1 13h10l1-13 M9 7V4h6v3',panelLeft:'M3 5h18v14H3z M9 5v14',panelRight:'M3 5h18v14H3z M15 5v14',mic:'M12 3a3 3 0 0 0-3 3v6a3 3 0 0 0 6 0V6a3 3 0 0 0-3-3z M5 11a7 7 0 0 0 14 0 M12 18v3',note:'M9 18V5l12-2v13 M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0 M21 16a3 3 0 1 1-6 0 3 3 0 0 1 6 0',stop:'M6 6h12v12H6z',export:'M12 3v12 M7 10l5 5 5-5 M4 19h16'}
function icon(name){return '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="'+(icons[name]||icons.wave)+'"/></svg>'}
document.querySelectorAll('i[data-icon]').forEach(x=>x.innerHTML=icon(x.dataset.icon))
const NOTE_NAMES=['C','C#','D','D#','E','F','F#','G','G#','A','A#','B']
const midiName=m=>NOTE_NAMES[m%12]+(Math.floor(m/12)-1)
const uid=()=>crypto.randomUUID()

let data,scope='chapter',busy=false,current,saveQueue=Promise.resolve(),version=0
let activeWorkspace='narration'
let stream,recorder,context,buffer,editing,refSerial=0,frame,alertTimer
let voiceDecoded=null,voiceTrimStart=0,voiceTrimEnd=0,voiceTrimmer=null
let clipDecoded=null,clipTrimStart=0,clipTrimEnd=0,clipTrimmer=null,editingClip=null
let clipStream,clipRecorder,clipContext,clipFrame
let backingDecoded=null,backingTrimmer=null,backingSerial=0
const ROLL_ZOOMS=[32,48,64,96,128,160]
let rollBeatWidth=64,rollCursor=0,rollPlayRAF=null,rollPlayMode=null
const {livePitch,pitchOffset,gradeTake,holdText,encodeMonoWav,songHasWords,computeSongStepState,missingSongSyllables}=window.KaraokeTools
let activeSingingArea='melody',selectedClipIdx=0,clipSeqPlaying=false
const collapsedClipGroups=new Set(),expandedPhrases=new Set()
let lyricsTargetPhrase='all'
const clipAudio=new Audio()
const songMixFingerprints=new Map()
let trimAudioCtx=null,trimSource=null,trimTimer=null,activeTrimPlay=null,announceTimer=null
let singRendering=false,singStopping=false,seedvcRefining=false,dirty=false
const ref=new Audio()
const project=()=>data.projects[data.current]
const texts=()=>project().scripts[project().lang]
const sample=()=>data.voices.find(x=>x.id===project().voice)
const assignments=()=>project().assignments?.[project().lang]||[]
const READING_PROMPTS=[
  'The beautiful voice of a young boy rose through the cold evening air, and she thought we should measure each joyful phrase. Bring your thick yellow scarf, choose five fresh oranges, and sing how far the river goes.',
  'Широкая южная ночь окутала город, и мы тихо пели о счастье, весне и любви. Жёлтые фонари цветут вдоль реки, а мальчик играет на флейте и ждёт друзей.',
  'When I opened the window this morning, someone was playing guitar in the courtyard. I put the kettle on and stayed to listen for a while.',
  'Сегодня утром я открыл окно и услышал, как во дворе кто-то играет на гитаре. Я поставил чайник и решил послушать ещё немного.',
  ''
]
const NEW_SINGER_VALUE='__new__'
let clipCaptureMode='syllables',guidedCaptureMode='karaoke'
let guidedLongBuf=null,guidedLongDecoded=null,guidedLongTrimmer=null,guidedLongStart=0,guidedLongEnd=0
const singingData=()=>{
  if(!data.singing){
    data.singing={clips:[],singers:[],songs:[{id:uid(),title:'',bpm:90,offset:0,backingFile:null,backingName:'',backingDuration:0,backingStart:0,backingEnd:null,backingGain:0.7,vocalGain:1.0,defaultClipId:null,phrases:[{id:uid(),voiceClipId:null,notes:[{id:uid(),beat:0,beats:1,midi:60,lyric:''}]}],lastFolder:null,lastSeconds:0}],current:0}
  }
  if(!Array.isArray(data.singing.singers))data.singing.singers=[]
  return data.singing
}
function allSingers(){
  const sd=singingData(),voiceIds=new Set(data.voices.map(v=>v.id))
  const fromVoices=data.voices.map(v=>({id:v.id,name:v.name,hasReading:true}))
  const fromCustom=sd.singers.filter(s=>!voiceIds.has(s.id)).map(s=>({id:s.id,name:s.name,hasReading:false}))
  return [...fromVoices,...fromCustom]
}
function singerLabel(s){return s.hasReading?s.name:`${s.name} (clips)`}
function addCustomSinger(name){
  const clean=String(name||'').trim()
  if(!clean)throw Error('Enter a name for the new singer.')
  const singer={id:uid(),name:clean}
  singingData().singers.push(singer)
  if(!song().defaultClipId)song().defaultClipId=singer.id
  return singer
}
async function saveLongerSingerSample({targetSingerId,newName,text,wavBuf}){
  const cleanText=String(text||'').trim()
  if(!cleanText)throw Error('Enter the exact words spoken in this sample.')
  if(!wavBuf)throw Error('Record a longer sample first.')
  const sd=singingData()
  const existingVoice=targetSingerId&&data.voices.find(v=>v.id===targetSingerId)
  if(existingVoice){
    await api.replaceVoice(existingVoice.id,wavBuf)
    existingVoice.text=cleanText
    const cleanNew=String(newName||'').trim()
    if(cleanNew)existingVoice.name=cleanNew
    await save()
    return existingVoice
  }
  const existingCustom=targetSingerId&&sd.singers.find(s=>s.id===targetSingerId)
  if(existingCustom){
    const resolvedName=String(newName||'').trim()||existingCustom.name
    const id=await api.record(wavBuf,existingCustom.id)
    const voice={id,name:resolvedName,text:cleanText}
    data.voices.push(voice)
    sd.singers=sd.singers.filter(s=>s.id!==existingCustom.id)
    if(!project().voice)project().voice=id
    await save()
    return voice
  }
  const cleanName=String(newName||'').trim()
  if(!cleanName)throw Error('Enter a name for the new singer.')
  const id=await api.record(wavBuf)
  const voice={id,name:cleanName,text:cleanText}
  data.voices.push(voice)
  if(!project().voice)project().voice=id
  if(!song().defaultClipId||!allSingers().some(s=>s.id===song().defaultClipId))song().defaultClipId=id
  await save()
  return voice
}
const song=()=>singingData().songs[singingData().current]
const seedvcConfig=()=>{
  const sd=singingData()
  if(!sd.seedvc||typeof sd.seedvc!=='object'){
    sd.seedvc={dir:'',python:'',steps:35,shift:0,offline:true}
  }
  return sd.seedvc
}
const baseName=p=>String(p||'').split(/[\\/]/).filter(Boolean).pop()||''
const findClip=id=>singingData().clips.find(c=>c.id===id)
const SOURCE_LABELS={clip:'Clip',recording:'Recording','tts-phrase':'TTS phrase','tts-word':'TTS word'}
const sourceLabel=code=>SOURCE_LABELS[code]||code
function sourceSummaryText(sources){
  const order=['recording','clip','tts-phrase','tts-word']
  const counts={}
  for(const s of sources||[])counts[s]=(counts[s]||0)+1
  const parts=order.filter(k=>counts[k]>0).map(k=>`${counts[k]} ${sourceLabel(k)}`)
  return parts.length?'Sources: '+parts.join(' · '):''
}
const seconds=s=>Math.floor(s/60)+':'+String(Math.floor(s%60)).padStart(2,'0')
function announce(msg){
  const el=$('trimAnnounce')
  if(!el)return
  el.textContent=msg
  clearTimeout(announceTimer)
  announceTimer=setTimeout(()=>{el.textContent=''},1000)
}
function problem(e){
  const msg=String(e.message||e).replace(/^Error invoking remote method '[^']+': Error: /,'')
  if($('sample').open){$('warning').textContent=msg;return}
  if($('clipDialog').open){$('clipWarning').textContent=msg;return}
  $('alert').hidden=false;$('alert').textContent=msg
  clearTimeout(alertTimer);alertTimer=setTimeout(()=>$('alert').hidden=true,12000)
}
window.onunhandledrejection=e=>problem(e.reason)
$('alert').onclick=()=>$('alert').hidden=true

// Workspace tabs (Narration / Singing)
const workspaceTabs=[$('tab-narration'),$('tab-singing')]
function selectWorkspace(name){
  activeWorkspace=name
  const isSing=name==='singing'
  $('tab-narration').setAttribute('aria-selected',String(!isSing))
  $('tab-narration').tabIndex=isSing?-1:0
  $('tab-singing').setAttribute('aria-selected',String(isSing))
  $('tab-singing').tabIndex=isSing?0:-1
  $('panel-narration').hidden=isSing
  $('panel-singing').hidden=!isSing
  stopTrimAudio()
  if(isSing)drawSinging()
  else if(data)draw()
}
workspaceTabs.forEach((tab,i)=>{
  tab.onclick=()=>selectWorkspace(i===0?'narration':'singing')
  tab.onkeydown=e=>{
    if(e.key==='ArrowRight'||e.key==='ArrowLeft'){
      e.preventDefault()
      const next=workspaceTabs[(i+1)%workspaceTabs.length]
      next.focus()
      next.click()
    }
  }
})

// Audio slice helper returning an AudioBuffer-like view for wav()
function sliceAudioView(audio,startSec,endSec){
  const sr=audio.sampleRate
  const s=Math.max(0,Math.min(audio.length-1,Math.round(startSec*sr)))
  const e=Math.max(s+1,Math.min(audio.length,Math.round(endSec*sr)))
  return {
    sampleRate:sr,
    numberOfChannels:audio.numberOfChannels,
    length:e-s,
    getChannelData:ch=>audio.getChannelData(ch).subarray(s,e)
  }
}

function stopTrimAudio(){
  clearInterval(trimTimer);trimTimer=null
  if(trimSource){try{trimSource.stop()}catch{}trimSource=null}
  if(activeTrimPlay){activeTrimPlay.onStop?.();activeTrimPlay=null}
}

// Reusable interactive waveform trimmer with draggable start/end markers
function createTrimmer(host,opts){
  const {audio,minLength=0.15,maxLength=null,onChange,label='Audio'}=opts
  const duration=audio.duration
  let start=Math.max(0,Math.min(opts.start??0,Math.max(0,duration-minLength)))
  let end=Math.max(start+Math.min(minLength,duration),Math.min(opts.end??duration,duration))
  const wrap=document.createElement('div');wrap.className='trimmer'
  const bar=document.createElement('div');bar.className='trim-bar'
  const playBtn=document.createElement('button');playBtn.type='button';playBtn.className='play';playBtn.setAttribute('aria-label','Play trimmed '+label)
  playBtn.innerHTML=icon('play')
  const stage=document.createElement('div');stage.className='trim-stage'
  const canvas=document.createElement('canvas');canvas.width=720;canvas.height=112
  const maskL=document.createElement('div');maskL.className='trim-mask trim-mask-left'
  const maskR=document.createElement('div');maskR.className='trim-mask trim-mask-right'
  const playhead=document.createElement('div');playhead.className='trim-playhead';playhead.hidden=true
  const handleS=document.createElement('button');handleS.type='button';handleS.className='trim-handle trim-handle-start'
  handleS.setAttribute('aria-label',`Start trim marker for ${label}. Use left and right arrow keys to adjust.`)
  const handleE=document.createElement('button');handleE.type='button';handleE.className='trim-handle trim-handle-end'
  handleE.setAttribute('aria-label',`End trim marker for ${label}. Use left and right arrow keys to adjust.`)
  stage.append(canvas,maskL,maskR,playhead,handleS,handleE)
  bar.append(playBtn,stage)

  const meta=document.createElement('div');meta.className='trim-meta'
  const readout=document.createElement('span');readout.className='trim-readout'
  const resetBtn=document.createElement('button');resetBtn.type='button';resetBtn.className='small';resetBtn.textContent='Reset trim'
  meta.append(readout,resetBtn)
  wrap.append(bar,meta)
  host.replaceChildren(wrap)
  host.hidden=false

  wave(canvas,audio.getChannelData(0))

  const clampStart=v=>{
    let next=Math.max(0,Math.min(v,end-Math.min(minLength,duration)))
    if(maxLength!=null&&end-next>maxLength)next=end-maxLength
    return Math.round(next*100)/100
  }
  const clampEnd=v=>{
    let next=Math.min(duration,Math.max(v,start+Math.min(minLength,duration)))
    if(maxLength!=null&&next-start>maxLength)next=start+maxLength
    return Math.round(next*100)/100
  }
  function paint(notify=true){
    const sp=duration>0?(start/duration)*100:0
    const ep=duration>0?(end/duration)*100:100
    maskL.style.width=sp+'%'
    maskR.style.width=Math.max(0,100-ep)+'%'
    handleS.style.left=sp+'%'
    handleE.style.left=ep+'%'
    handleS.setAttribute('aria-valuetext',start.toFixed(2)+' seconds')
    handleE.setAttribute('aria-valuetext',end.toFixed(2)+' seconds')
    const kept=Math.max(0,end-start)
    readout.textContent=`Start ${start.toFixed(2)} s · End ${end.toFixed(2)} s · Kept ${kept.toFixed(2)} s`
    resetBtn.hidden=!(start>0.01||end<duration-0.01)
    if(notify)onChange?.(start,end)
  }
  function secFromClientX(clientX){
    const r=stage.getBoundingClientRect()
    return r.width>0?((clientX-r.left)/r.width)*duration:0
  }
  function bindHandle(handle,isStart){
    handle.addEventListener('pointerdown',e=>{
      if(e.button!==0)return
      e.preventDefault();e.stopPropagation()
      handle.setPointerCapture(e.pointerId)
      handle.classList.add('dragging')
    })
    handle.addEventListener('pointermove',e=>{
      if(!handle.hasPointerCapture(e.pointerId))return
      const sec=secFromClientX(e.clientX)
      if(isStart)start=clampStart(sec)
      else end=clampEnd(sec)
      paint(true)
    })
    handle.addEventListener('lostpointercapture',()=>{
      handle.classList.remove('dragging')
      announce(`${label} ${isStart?'start':'end'} trim at ${(isStart?start:end).toFixed(2)} seconds`)
    })
    handle.addEventListener('keydown',e=>{
      if(e.key!=='ArrowLeft'&&e.key!=='ArrowRight')return
      e.preventDefault()
      const step=(e.shiftKey?0.25:0.05)*(e.key==='ArrowRight'?1:-1)
      if(isStart)start=clampStart(start+step)
      else end=clampEnd(end+step)
      paint(true)
      announce(`${label} ${isStart?'start':'end'} trim at ${(isStart?start:end).toFixed(2)} seconds`)
    })
  }
  bindHandle(handleS,true)
  bindHandle(handleE,false)
  stage.addEventListener('click',e=>{
    if(e.target===handleS||e.target===handleE)return
    const sec=secFromClientX(e.clientX)
    if(Math.abs(sec-start)<=Math.abs(sec-end))start=clampStart(sec)
    else end=clampEnd(sec)
    paint(true)
  })
  resetBtn.onclick=()=>{
    start=0;end=duration
    if(maxLength!=null&&end>maxLength)end=maxLength
    paint(true)
  }
  const owner={onStop:()=>{playBtn.innerHTML=icon('play');playhead.hidden=true}}
  playBtn.onclick=()=>{
    if(activeTrimPlay===owner){stopTrimAudio();return}
    stopTrimAudio()
    ref.pause();$('player').pause()
    if(!trimAudioCtx||trimAudioCtx.state==='closed')trimAudioCtx=new AudioContext()
    trimAudioCtx.resume().catch(()=>{})
    const src=trimAudioCtx.createBufferSource()
    src.buffer=audio
    src.connect(trimAudioCtx.destination)
    const dur=Math.max(0.02,end-start)
    const t0=trimAudioCtx.currentTime
    trimSource=src;activeTrimPlay=owner
    playBtn.innerHTML=icon('pause');playhead.hidden=false
    src.onended=()=>{if(trimSource===src)stopTrimAudio()}
    src.start(0,start,dur)
    trimTimer=setInterval(()=>{
      if(!trimAudioCtx||trimSource!==src)return
      const cur=start+(trimAudioCtx.currentTime-t0)
      if(cur>=end){stopTrimAudio();return}
      playhead.style.left=(cur/duration)*100+'%'
    },40)
  }
  paint(false)
  return {getRange:()=>({start,end}),setRange:(s,e)=>{start=s;end=e;paint(true)},togglePlay:()=>playBtn.click()}
}

async function showAnalysis(host,request,trimmer,applyTiming=false){
  const row=document.createElement('div')
  row.className='audio-advice'
  row.textContent='Analyzing locally…'
  host.append(row)
  const current=song()
  const before=[current.bpm,current.offset,current.backingStart]
  try{
    const result=await api.singAnalyze(request)
    if(!row.isConnected)return
    const details=[]
    if(result.clipping)details.push('Possible clipping')
    if(result.midi)details.push(`Suggested pitch ${midiName(result.midi)} · ${result.hz} Hz`)
    if(request.kind==='backing'){
      details.push(result.bpm?`Estimated ${result.bpm} BPM · beat 0 at ${result.offset} s after suggested trim`:'No steady beat detected')
    }
    row.textContent=details.join(' · ')
    const button=document.createElement('button')
    button.type='button';button.className='small'
    button.textContent=`Use trim ${result.start.toFixed(2)}–${result.end.toFixed(2)} s`
    button.onclick=()=>{
      stopTrimAudio()
      trimmer.setRange(result.start,result.end)
      if(result.bpm)setTiming(result.offset)
    }
    row.append(button)
    function setTiming(offset){
      current.bpm=result.bpm;current.offset=offset;current.beatGrid=result.beatGrid
      $('songBpm').value=current.bpm;$('songOffset').value=current.offset
      refreshScoreWarning();save()
    }
    if(applyTiming&&result.bpm&&current===song()&&before.every((v,i)=>v===[current.bpm,current.offset,current.backingStart][i])){
      if(current.instrumentals==null&&current.backingFile===request.file)setAreas(result.instrumentals||[])
      setTiming(result.start+result.offset)
    }
    if(request.kind==='clip'&&result.midi){
      const pitch=document.createElement('button')
      pitch.type='button';pitch.className='small';pitch.textContent='Use pitch for new notes'
      pitch.onclick=()=>{
        current.suggestedPitch=result.midi
        if(current.phrases.length===1&&current.phrases[0].notes.length===1&&!current.phrases[0].notes[0].lyric){
          current.phrases[0].notes[0].midi=result.midi
        }
        save()
      }
      row.append(pitch)
    }
  }catch(error){row.textContent=error.message}
}

function save(){
  dirty=true
  const v=++version,copy=structuredClone(data)
  $('saved').textContent='Saving…'
  saveQueue=saveQueue.then(()=>api.save(copy)).then(()=>{
    if(v===version){dirty=false;$('saved').textContent='Saved locally'}
  }).catch(e=>{$('saved').textContent='Save failed';problem(e)})
  return saveQueue
}
function saveClipsChecked(){
  const v=++version,copy=structuredClone(data)
  $('saved').textContent='Saving…'
  const pending=saveQueue.then(()=>api.save(copy))
  saveQueue=pending.then(()=>{if(v===version)$('saved').textContent='Saved locally'},e=>{
    $('saved').textContent='Save failed';problem(e)
  })
  return pending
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
    const a=document.createElement('b'),span=document.createElement('span')
    a.textContent=String(i+1).padStart(2,'0');span.textContent=name
    b.append(a,span);b.title=name
    if(i===project().index)b.className='active'
    b.onclick=()=>{project().index=i;draw();save()}
    return b
  }))
  $('remove').hidden=texts().length<2
}
function count(){
  const el=$('script'),words=el.value.replace(/\[\[pause:(?:0\.25|0\.5|1)\]\]/g,' ').trim().split(/\s+/).filter(Boolean).length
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
$('markerGuideButton').onclick=()=>{$('markerGuide').showModal()}
$('copyMarkerPrompt').onclick=async()=>{
  try{
    await api.copyMarkerPrompt()
    $('markerStatus').textContent='Copied. Paste the prompt into an AI tool and append your script.'
  }catch{
    $('markerStatus').textContent='Could not copy the prompt. Try again.'
  }
}
function pauseAtSelection(){
  const el=$('script')
  for(const match of el.value.matchAll(/\[\[pause:(?:0\.25|0\.5|1)\]\]/g)){
    const end=match.index+match[0].length
    if(match.index<=el.selectionStart && el.selectionEnd<=end)return [match.index,end]
  }
}
function updatePauseCue(){
  const cue=$('pauseCue'), range=pauseAtSelection()
  cue.options[0].textContent=range?'Change pause':'Insert pause'
  cue.options[4].hidden=!range
  cue.disabled=!range && $('script').selectionStart!==$('script').selectionEnd
}
$('script').addEventListener('selectionchange',updatePauseCue)
$('pauseCue').onchange=e=>{
  const el=$('script'), choice=e.target.value
  if(!choice)return
  const range=pauseAtSelection()
  e.target.value=''
  if(!range && el.selectionStart!==el.selectionEnd)return
  const value=choice==='remove'?' ':'[[pause:'+choice.split(' ')[0]+']]'
  el.setRangeText(value,...(range||[el.selectionStart,el.selectionEnd]),'end')
  el.focus()
  el.dispatchEvent(new Event('input',{bubbles:true}))
  updatePauseCue()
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
  const p=project(),index=p.index,lang=p.lang,chapterText=texts()[index]
  if(!chapterText.trim())return problem('Add some text to this chapter first.')
  if(!sample())return problem('Add a voice sample first.')
  const previousText=p.previousTexts?.[lang]?.[index]
  const result=await api.plan({text:chapterText,previousText,assignments:assignments()[index]||[]})
  if(project()!==p||p.index!==index||p.lang!==lang||texts()[index]!==chapterText)return
  const rules=result.assignments
  if(previousText!=null){
    assignments()[index]=rules
    p.previousTexts[lang][index]=null
    save()
  }
  const rows=result.passages.map(({text,occurrence},i)=>{
    const row=document.createElement('div')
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
    const actions=document.createElement('div')
    actions.className='pair'
    for(const format of ['wav','mp3']){
      const button=document.createElement('button')
      button.type='button'
      button.className='small'
      button.textContent=format.toUpperCase()
      button.setAttribute('aria-label','Export passage '+(i+1)+' as '+button.textContent)
      button.onclick=()=>{
        if(busy||project()!==p||p.index!==index||p.lang!==lang||texts()[index]!==chapterText)return
        $('passageVoices').close()
        generate('passage',{onlyIndex:i,format})
      }
      actions.append(button)
    }
    row.append(text,select,actions)
    return row
  })
  $('passageList').replaceChildren(...rows)
  $('passageVoices').showModal()
}
document.addEventListener('selectionchange',()=>{if(data&&activeWorkspace==='narration')count()})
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
$('play').onclick=()=>{if(ref.paused){stopTrimAudio();$('player').pause();return ref.play()}ref.pause()}
ref.onplay=()=>$('play').firstChild.innerHTML=icon('pause')
ref.onpause=()=>$('play').firstChild.innerHTML=icon('play')
$('player').onplay=()=>{ref.pause();stopTrimAudio()}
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
  voiceDecoded=audio
  voiceTrimStart=0
  voiceTrimEnd=Math.min(audio.duration,30.0)
  const validateVoiceRange=(s,e)=>{
    voiceTrimStart=s;voiceTrimEnd=e
    const kept=e-s
    if(kept<3||kept>30.05){
      $('warning').textContent=kept<3?'Keep at least 3 seconds — ideally 10 to 15.':'Trim this clip down to 30 seconds or less (10–15 s is ideal).'
      $('saveVoice').disabled=true
      buffer=null
      return
    }
    try{
      buffer=wav(sliceAudioView(audio,s,e))
      $('warning').textContent=''
      $('saveVoice').disabled=false
    }catch(err){
      $('warning').textContent=err.message
      $('saveVoice').disabled=true
      buffer=null
    }
  }
  voiceTrimmer=createTrimmer($('voiceTrimmerHost'),{
    audio,
    start:voiceTrimStart,
    end:voiceTrimEnd,
    minLength:3.0,
    maxLength:30.0,
    label:'voice sample',
    onChange:validateVoiceRange
  })
  validateVoiceRange(voiceTrimStart,voiceTrimEnd)
  if(audio.duration<=160)showAnalysis($('voiceTrimmerHost'),{kind:'voice',bytes:wav(audio)},voiceTrimmer)
}
function modal(mode){
  ref.pause();$('player').pause();stopTrimAudio();buffer=null;voiceDecoded=null;editing=mode==='edit'
  $('guide').textContent=mode==='record'?'Read the words below naturally. Drag the orange markers to trim before saving.':'Drag the orange markers to keep 3–30 seconds, and match the transcript to the trimmed clip.'
  $('modalTitle').textContent=editing?'Voice details & trim':mode==='record'?'Record a sample':'Import a sample'
  $('sampleName').value=editing?sample().name:'Voice '+String(data.voices.length+1).padStart(2,'0')
  $('transcript').value=editing?sample().text:mode==='record'?(project().lang==='ru'
    ?'Сегодня утром я открыл окно и услышал, как во дворе кто-то играет на гитаре. Я поставил чайник и решил послушать ещё немного.'
    :'When I opened the window this morning, someone was playing guitar in the courtyard. I put the kettle on and stayed to listen for a while.') :''
  $('capture').hidden=mode!=='record';$('saveVoice').disabled=!editing
  $('warning').textContent='';$('voiceTrimmerHost').hidden=true;$('voiceTrimmerHost').replaceChildren()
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
    stopTrimAudio();$('voiceTrimmerHost').hidden=true;$('saveVoice').disabled=true;buffer=null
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
  recorder=null;release();stopTrimAudio();buffer=null;voiceDecoded=null
}
$('sampleForm').onsubmit=async e=>{
  e.preventDefault()
  const name=$('sampleName').value.trim(),text=$('transcript').value.trim()
  if(!text||!name||(!editing&&!buffer))return problem('Provide a name, recording and transcript.')
  $('saveVoice').disabled=true
  try{
    if(editing){
      const trimmed=voiceDecoded&&(voiceTrimStart>0.01||voiceTrimEnd<voiceDecoded.duration-0.01)
      if(trimmed&&buffer)await api.replaceVoice(sample().id,buffer)
      Object.assign(sample(),{name,text})
    }else{
      const id=await api.record(buffer)
      data.voices.push({id,name,text});project().voice=id
    }
    await save();$('sample').close();draw()
  }finally{$('saveVoice').disabled=false}
}

const selectedClips=new Set()
let selectingClips=false,clipAnchor=null,changingClips=false

function updateClipSelection(){
  $('selectClips').textContent=selectingClips?'Done':'Select'
  $('selectClips').setAttribute('aria-pressed',String(selectingClips))
  $('selectionCount').textContent=selectingClips?selectedClips.size+' selected':''
  $('clipSelectionActions').hidden=!selectingClips
  $('assignSelection').disabled=$('deleteSelection').disabled=changingClips||!selectedClips.size
  $('selectClips').disabled=changingClips
  for(const input of $('clipList').querySelectorAll('input[data-clip-id]')){
    input.checked=selectedClips.has(input.dataset.clipId)
    input.closest('.clip-item').classList.toggle('marked',input.checked)
  }
}
function setClipSelectionMode(enabled){
  selectingClips=enabled
  selectedClips.clear()
  clipAnchor=null
  if(enabled)fillSingerSelect($('assignSelectionTo'),null,{allowNew:false})
  drawSinging()
  $('selectClips').focus()
}
function toggleClipSelection(id,range){
  if(changingClips)return
  const order=Array.from($('clipList').querySelectorAll('input[data-clip-id]'), input=>input.dataset.clipId)
  const start=order.indexOf(clipAnchor),end=order.indexOf(id)
  if(end<0)return
  if(range&&start>=0){
    for(const key of order.slice(Math.min(start,end),Math.max(start,end)+1))selectedClips.add(key)
  }else{
    if(selectedClips.has(id))selectedClips.delete(id)
    else selectedClips.add(id)
    clipAnchor=id
  }
  updateClipSelection()
}
$('selectClips').onclick=()=>setClipSelectionMode(!selectingClips)
$('assignSelection').onclick=async()=>{
  if(changingClips||!selectedClips.size)return
  const singer=$('assignSelectionTo').value||null
  const clips=orderedClips().filter(c=>selectedClips.has(c.id))
  stopClipPlayback()
  for(const clip of clips)assignAndMoveClipLocal(clip.id,singer)
  setClipSelectionMode(false)
  await save()
}
async function trashClips(ids){
  if(changingClips||!ids.length)return
  const count=ids.length
  if(!confirm(`Move ${count} clip${count===1?'':'s'} to the Trash?`))return
  changingClips=true
  updateClipSelection()
  stopClipPlayback()
  const removed=new Set()
  try{
    for(const id of ids){
      await api.singDeleteClip(id)
      removed.add(id)
    }
  }catch(e){problem(e)}
  finally{
    const sd=singingData()
    sd.clips=sd.clips.filter(c=>!removed.has(c.id))
    for(const s of sd.songs){
      if(removed.has(s.defaultClipId))s.defaultClipId=sd.clips[0]?.id||null
      for(const p of s.phrases)if(removed.has(p.voiceClipId))p.voiceClipId=null
    }
    for(const id of removed)selectedClips.delete(id)
    if(removed.size)await save()
    changingClips=false
    if(!selectedClips.size)selectingClips=false
    drawSinging()
    if(!$("clipDialog").open)$("selectClips").focus()
  }
  return removed.size===count
}
$('deleteSelection').onclick=()=>trashClips([...selectedClips])
function orderedClips(){
  const sd=singingData(),out=[],seen=new Set()
  for(const s of allSingers()){
    for(const c of sd.clips){
      if(c.singerId===s.id){out.push(c);seen.add(c.id)}
    }
  }
  for(const c of sd.clips)if(!seen.has(c.id))out.push(c)
  return out
}
function assignAndMoveClipLocal(clipId,toSingerId,beforeClipId=null){
  const sd=singingData()
  const idx=sd.clips.findIndex(c=>c.id===clipId)
  if(idx<0)return
  const [moved]=sd.clips.splice(idx,1)
  moved.singerId=toSingerId||null
  if(beforeClipId&&beforeClipId!==clipId){
    const toIdx=sd.clips.findIndex(c=>c.id===beforeClipId)
    if(toIdx>=0){sd.clips.splice(toIdx,0,moved);return}
  }
  sd.clips.push(moved)
}
function fillSingerSelect(sel,selectedId,{allowUnassigned=true,allowNew=true}={}){
  const opts=[]
  if(allowUnassigned)opts.push(new Option('Unassigned',''))
  for(const s of allSingers())opts.push(new Option(singerLabel(s),s.id))
  if(allowNew)opts.push(new Option('+ New singer…',NEW_SINGER_VALUE))
  sel.replaceChildren(...opts)
  if(selectedId===NEW_SINGER_VALUE&&allowNew){sel.value=NEW_SINGER_VALUE;return}
  if(selectedId&&allSingers().some(s=>s.id===selectedId)){sel.value=selectedId;return}
  if(allowUnassigned)sel.value=''
  else if(allSingers().length)sel.value=allSingers()[0].id
  else if(allowNew)sel.value=NEW_SINGER_VALUE
}
function reorderPhrasesLocal(phrases,fromIdx,toIdx){
  if(fromIdx<0||toIdx<0||fromIdx>=phrases.length||toIdx>=phrases.length||fromIdx===toIdx)return phrases
  const list=[...phrases]
  const [moved]=list.splice(fromIdx,1)
  list.splice(toIdx,0,moved)
  const origin=Math.min(...phrases.flatMap(p=>p.notes.map(n=>Number(n.beat)||0)),0)
  let cursor=origin
  for(const p of list){
    if(!p.notes.length)continue
    const firstBeat=Math.min(...p.notes.map(n=>Number(n.beat)||0))
    for(const n of p.notes){
      const rel=Math.max(0,(Number(n.beat)||0)-firstBeat)
      n.beat=cursor+rel
    }
    const maxEnd=Math.max(...p.notes.map(n=>(Number(n.beat)||0)+(Number(n.beats)||1)))
    cursor=maxEnd+0.5
  }
  return list
}
function moveSongNoteLocal(phrases,fromP,fromN,toP,toN){
  if(!phrases[fromP]?.notes?.[fromN]||!phrases[toP])return phrases
  if(fromP!==toP&&phrases[fromP].notes.length<=1)return phrases
  const origins=new Map([
    [fromP,Math.min(...phrases[fromP].notes.map(n=>Number(n.beat)||0))],
    [toP,Math.min(...phrases[toP].notes.map(n=>Number(n.beat)||0))]
  ])
  const [moved]=phrases[fromP].notes.splice(fromN,1)
  const clamped=Math.max(0,Math.min(phrases[toP].notes.length,toN))
  phrases[toP].notes.splice(clamped,0,moved)
  for(const pIdx of new Set([fromP,toP])){
    let cursor=origins.get(pIdx)??0
    for(const n of phrases[pIdx].notes){
      n.beat=cursor
      cursor+=Number(n.beats)||1
    }
  }
  return phrases
}

// Singing workspace
function drawSinging(){
  const sd=singingData()
  if(!sd.songs.length){
    sd.songs.push({id:uid(),title:'',bpm:90,offset:0,backingFile:null,backingName:'',backingDuration:0,backingStart:0,backingEnd:null,backingGain:0.7,vocalGain:1.0,defaultClipId:data.voices[0]?.id||null,phrases:[{id:uid(),voiceClipId:null,notes:[{id:uid(),beat:0,beats:1,midi:60,lyric:''}]}],lastFolder:null,lastSeconds:0})
    sd.current=0
  }
  sd.current=Math.min(sd.current,sd.songs.length-1)
  const s=song()
  options('songSelect',sd.songs.map(x=>x.title||'Untitled song'),sd.current)
  $('songTitle').value=s.title||''
  $('lyrics').value=s.lyrics||''
  $('songBpm').value=s.bpm
  refreshTempoControls(s)
  $('songOffset').value=s.offset
  $('backingName').textContent=s.backingName||'None imported'
  $('clipCount').textContent=sd.clips.length

  // Clips list grouped by Singer & transport bar
  const ordered=orderedClips()
  const clipIds=new Set(ordered.map(c=>c.id))
  for(const id of selectedClips)if(!clipIds.has(id))selectedClips.delete(id)
  const clipNowIdx=ordered.length?Math.max(0,Math.min(ordered.length-1,selectedClipIdx)):0
  selectedClipIdx=clipNowIdx
  $('clipPrev').disabled=!ordered.length
  $('clipPlayPause').disabled=!ordered.length
  $('clipNext').disabled=!ordered.length
  $('clipPlayPause').innerHTML=icon(clipSeqPlaying?'pause':'play')
  $('clipNow').textContent=ordered.length?`${clipNowIdx+1}/${ordered.length} · ${ordered[clipNowIdx].lyric}`:'Space plays all'

  const renderClipRow=(clip,groupSingerId)=>{
    const idx=ordered.findIndex(c=>c.id===clip.id)
    const row=document.createElement('div');row.className='clip-item'+(idx===clipNowIdx?' selected':'')
    const grip=document.createElement('span');grip.className='drag-handle';grip.textContent='⋮⋮'
    grip.title='Drag to reorder or assign to a singer'
    grip.onpointerdown=()=>{row.draggable=true}
    grip.onpointerup=()=>{row.draggable=false}
    row.ondragstart=e=>{e.dataTransfer.effectAllowed='move';e.dataTransfer.setData('text/plain','clip:'+clip.id)}
    row.ondragend=()=>{row.draggable=false;document.querySelectorAll('.drag-over').forEach(el=>el.classList.remove('drag-over'))}
    row.ondragover=e=>{
      if(e.dataTransfer.types.includes('text/plain')){e.preventDefault();row.classList.add('drag-over')}
    }
    row.ondragleave=()=>row.classList.remove('drag-over')
    row.ondrop=async e=>{
      e.preventDefault();row.classList.remove('drag-over')
      const payload=e.dataTransfer.getData('text/plain')
      if(!payload.startsWith('clip:'))return
      assignAndMoveClipLocal(payload.slice(5),groupSingerId,clip.id)
      await save();drawSinging()
    }
    const play=document.createElement('button');play.type='button';play.className='play';play.innerHTML=icon(clipSeqPlaying&&idx===clipNowIdx?'pause':'play')
    play.setAttribute('aria-label','Play clip '+clip.name)
    play.onclick=e=>{
      e.stopPropagation();setActiveSingingArea('clips')
      if(clipSeqPlaying&&idx===selectedClipIdx){stopClipPlayback();return}
      playClipAt(idx,false)
    }
    const meta=document.createElement('div');meta.className='clip-meta'
    const st=document.createElement('strong');st.textContent=clip.lyric
    const sm=document.createElement('small');sm.textContent=clip.name
    meta.append(st,sm)
    const sPick=document.createElement('select');sPick.className='clip-singer-select'
    sPick.setAttribute('aria-label',`Assign ${clip.name} to singer`)
    sPick.title='Assign clip to singer'
    sPick.append(new Option('Unassigned',''))
    for(const sg of allSingers())sPick.append(new Option(sg.name,sg.id))
    sPick.value=(clip.singerId&&allSingers().some(sg=>sg.id===clip.singerId))?clip.singerId:''
    sPick.onclick=e=>e.stopPropagation()
    sPick.onchange=async e=>{
      e.stopPropagation()
      assignAndMoveClipLocal(clip.id,sPick.value||null,null)
      await save();drawSinging()
    }
    const trim=document.createElement('button');trim.type='button';trim.className='small';trim.innerHTML=icon('scissors')
    trim.setAttribute('aria-label','Edit or trim '+clip.name)
    trim.onclick=e=>{e.stopPropagation();setActiveSingingArea('clips');openClipModal('edit',clip)}
    row.onclick=e=>{
      setActiveSingingArea('clips')
      if(selectingClips||e.metaKey||e.shiftKey){
        if(!selectingClips)setClipSelectionMode(true)
        toggleClipSelection(clip.id,e.shiftKey)
        return
      }
      selectedClipIdx=idx;drawSinging()
    }
    if(selectingClips){
      const check=document.createElement('input')
      check.type='checkbox'
      check.dataset.clipId=clip.id
      check.setAttribute('aria-label',`Select ${clip.lyric} · ${clip.name}`)
      check.onclick=e=>{e.stopPropagation();toggleClipSelection(clip.id,e.shiftKey)}
      row.append(check,play,meta)
    }else row.append(grip,play,meta,sPick,trim)
    return row
  }

  const renderGroup=(key,title,singerId,items)=>{
    const wrap=document.createElement('div');wrap.className='clip-group'
    const head=document.createElement('button');head.type='button';head.className='clip-group-head'
    const collapsed=collapsedClipGroups.has(key)
    head.textContent=(collapsed?'▸ ':'▾ ')+title
    const count=document.createElement('span');count.className='badge';count.textContent=String(items.length)
    head.append(count)
    head.onclick=()=>{if(collapsed)collapsedClipGroups.delete(key);else collapsedClipGroups.add(key);drawSinging()}
    head.ondragover=e=>{if(e.dataTransfer.types.includes('text/plain')){e.preventDefault();head.classList.add('drag-over')}}
    head.ondragleave=()=>head.classList.remove('drag-over')
    head.ondrop=async e=>{
      e.preventDefault();head.classList.remove('drag-over')
      const payload=e.dataTransfer.getData('text/plain')
      if(!payload.startsWith('clip:'))return
      assignAndMoveClipLocal(payload.slice(5),singerId,null)
      await save();drawSinging()
    }
    wrap.append(head)
    if(selectingClips&&items.length){
      const group=document.createElement('button')
      group.type='button';group.className='small'
      group.textContent='Select group'
      group.setAttribute('aria-label','Select group '+title)
      group.onclick=()=>{
        if(changingClips)return
        for(const clip of items)selectedClips.add(clip.id)
        updateClipSelection()
      }
      wrap.append(group)
    }
    const needed=missingSongSyllables(song(),singerId,sd.clips)
    if(needed.length){
      const row=document.createElement('div');row.className='clip-missing-row'
      row.title='Optional. These can be generated from a narration sample: '+needed.join(', ')
      const text=document.createElement('span')
      text.textContent=`${needed.length} syllable${needed.length===1?'':'s'} in this song not recorded`
      const recBtn=document.createElement('button');recBtn.type='button';recBtn.className='small'
      recBtn.textContent='Record'
      recBtn.onclick=e=>{e.stopPropagation();openGuidedModal({pack:'songMissing',singerId})}
      row.append(text,recBtn)
      wrap.append(row)
    }
    if(!collapsed){
      if(!items.length){
        const empty=document.createElement('div');empty.className='clip-group-empty';empty.textContent='Drag clips here to assign'
        wrap.append(empty)
      }else{
        for(const clip of items)wrap.append(renderClipRow(clip,singerId))
      }
    }
    return wrap
  }

  const groupNodes=[]
  const singers=allSingers()
  const knownIds=new Set(singers.map(x=>x.id))
  for(const sg of singers){
    groupNodes.push(renderGroup(sg.id,singerLabel(sg),sg.id,sd.clips.filter(c=>c.singerId===sg.id)))
  }
  const unassigned=sd.clips.filter(c=>!c.singerId||!knownIds.has(c.singerId))
  if(unassigned.length||!singers.length)groupNodes.push(renderGroup('unassigned','Unassigned',null,unassigned))
  $('clipList').replaceChildren(...groupNodes)
  updateClipSelection()
  updateActiveAreaStyles()

  // Default singer dropdown (Voices + clip-only Singers, plus + New singer…)
  const dSel=$('defaultSinger')
  dSel.disabled=false
  if(singers.length&&!singers.some(x=>x.id===s.defaultClipId))s.defaultClipId=singers[0].id
  const dOpts=[]
  if(!singers.length)dOpts.push(new Option('Choose or add a singer…',''))
  for(const sg of singers)dOpts.push(new Option(singerLabel(sg),sg.id))
  dOpts.push(new Option('+ New singer…',NEW_SINGER_VALUE))
  dSel.replaceChildren(...dOpts)
  dSel.value=singers.some(x=>x.id===s.defaultClipId)?s.defaultClipId:''

  // Mix sliders
  for(const [id,val] of [['backingGain',s.backingGain??0.7],['vocalGain',s.vocalGain??1.0]]){
    const el=$(id);el.value=val
    el.style.setProperty('--pct',(val-el.min)/(el.max-el.min)*100+'%')
    $(id+'Val').textContent=Number(val).toFixed(2)+'×'
  }

  // Render/play/export states
  drawInstrumentals()
  $('useSungVowels').checked=!!s.useSungVowels
  $('preferPhrases').checked=!!s.preferPhrases
  $('matchBacking').disabled=singRendering||!s.backingFile
  $('renderMix').disabled=singRendering||!s.backingFile||(!sd.clips.length&&!allSingers().length)
  $('renderMix').innerHTML=icon('wave')+(singRendering?(seedvcRefining?'Refining with Seed-VC…':'Rendering mix…'):'Render mix')
  $('stopSing').hidden=!singRendering
  if($('railStopSing'))$('railStopSing').hidden=!singRendering
  $('stopSing').disabled=singStopping
  $('stopSing').textContent=singStopping?'Stopping…':(seedvcRefining?'Stop refinement':'Stop render')
  $('singPlayRow').hidden=!s.lastFolder
  $('exportMix').disabled=!s.lastFolder
  const summary=sourceSummaryText(s.lastNoteSources)
  $('singSourceSummary').textContent=summary
  $('singSourceSummary').hidden=!summary
  const svc=seedvcConfig()
  $('seedvcDirText').textContent=svc.dir?baseName(svc.dir):'Not set'
  $('seedvcDirText').classList.toggle('set',!!svc.dir)
  $('seedvcPyText').textContent=svc.python||'Not set'
  $('seedvcPyText').classList.toggle('set',!!svc.python)
  $('seedvcSteps').value=svc.steps??35
  $('seedvcShift').value=svc.shift??0
  $('seedvcOffline').checked=svc.offline!==false
  const hasGuide=Boolean(s.seedvcGuidePath)
  $('seedvcGuideText').textContent=hasGuide?baseName(s.seedvcGuidePath):'Uses rendered Vocal.wav'
  $('seedvcGuideText').classList.toggle('set',hasGuide)
  $('clearSeedvcGuide').hidden=!hasGuide
  const hasSource=hasGuide||Boolean(s.lastFolder)
  const hasSinger=Boolean(s.defaultClipId&&(data.voices.some(v=>v.id===s.defaultClipId)||sd.clips.some(c=>c.id===s.defaultClipId)))
  $('refineSeedvc').disabled=singRendering||!svc.dir||!svc.python||!s.backingFile||!hasSource||!hasSinger
  $('refineSeedvc').textContent=seedvcRefining?'Refining with Seed-VC…':'Refine with Seed-VC'
  if(!singRendering){
    setStatus(s.title||'Untitled song',s.backingFile?'Ready to render mix':'Import a backing track and choose a singer')
  }

  drawPhrases()
  drawBackingTrimmer()
}

async function drawBackingTrimmer(){
  const s=song()
  backingDecoded=null;drawRoll()
  const serial=++backingSerial
  if(!s.backingFile){
    $('backingTrimmerHost').hidden=true
    $('backingTrimmerHost').replaceChildren()
    $('backingEmpty').hidden=false
    backingDecoded=null
    return
  }
  $('backingEmpty').hidden=true
  try{
    const bytes=await api.singBacking(s.backingFile)
    const audio=await decode(new Blob([bytes]))
    if(serial!==backingSerial||song()!==s)return
    backingDecoded=audio
    s.backingDuration=audio.duration
    if(s.backingEnd==null||s.backingEnd>audio.duration)s.backingEnd=audio.duration
    backingTrimmer=createTrimmer($('backingTrimmerHost'),{
      audio,
      start:s.backingStart||0,
      end:s.backingEnd,
      minLength:1.0,
      label:'backing track',
      onChange:(st,en)=>{s.backingStart=st;s.backingEnd=en;refreshScoreWarning();save()}
    })
    drawRoll()
    const apply=s.newBacking===s.backingFile
    delete s.newBacking
    showAnalysis($('backingTrimmerHost'),{kind:'backing',file:s.backingFile},backingTrimmer,apply)
  }catch(e){problem(e)}
}

function validateScore(s){
  if(!(s.bpm>=30&&s.bpm<=300))return 'Tempo must be between 30 and 300 BPM.'
  let prevEnd=0
  const all=s.phrases.flatMap(p=>p.notes)
  if(!all.length)return 'Add at least one note.'
  for(const p of s.phrases){
    for(const n of p.notes){
      if(!String(n.lyric||'').trim())return 'Each note needs a lyric syllable.'
      const start=(s.offset||0)+beatSeconds(s,n.beat)
      const dur=beatSeconds(s,n.beat+n.beats)-beatSeconds(s,n.beat)
      if(dur<.09999||dur>12.00001)return `“${n.lyric}” needs a length of 0.1–12 seconds. Use Fit timing.`
      if(start<prevEnd-.00001)return `“${n.lyric}” starts too early at beat ${n.beat}. Use Fit timing.`
      prevEnd=start+dur
      const available=(s.backingEnd??s.backingDuration)-(s.backingStart??0)
      if(available>0&&prevEnd>available+.00001)return `“${n.lyric}” ends ${(prevEnd-available).toFixed(2)} s past the trim. Extend it or use Fit timing.`
    }
  }
  return ''
}

function songFingerprint(s){
  return JSON.stringify({
    useSungVowels:!!s.useSungVowels,preferPhrases:!!s.preferPhrases,bpm:s.bpm,offset:s.offset,beatGrid:s.beatGrid,backingFile:s.backingFile,backingStart:s.backingStart,
    backingEnd:s.backingEnd,backingGain:s.backingGain,vocalGain:s.vocalGain,
    defaultClipId:s.defaultClipId,lyrics:s.lyrics,
    phrases:(s.phrases||[]).map(p=>({v:p.voiceClipId,n:(p.notes||[]).map(n=>[n.beat,n.beats,n.midi,n.lyric])}))
  })
}
function updateMixOutdatedBadge(){
  const s=song(),el=$('mixOutdated')
  if(!el)return
  const prev=songMixFingerprints.get(s.id)
  el.hidden=!(s.lastFolder&&prev&&prev!==songFingerprint(s))
}
function updateActiveAreaStyles(){
  for(const area of ['clips','backing','melody']){
    const el=$('area-'+area)
    if(el)el.classList.toggle('active-area',activeSingingArea===area)
  }
}
function setActiveSingingArea(area){
  if(activeSingingArea===area)return
  activeSingingArea=area
  updateActiveAreaStyles()
}
for(const area of ['clips','backing','melody']){
  const el=$('area-'+area)
  if(el)el.addEventListener('pointerdown',()=>setActiveSingingArea(area),true)
}
let clipSeqAuto=false
function stopClipPlayback(){
  clipAudio.pause()
  clipSeqPlaying=false;clipSeqAuto=false
  if($('clipPlayPause'))$('clipPlayPause').innerHTML=icon('play')
  document.querySelectorAll('#clipList .clip-item .play').forEach(b=>b.innerHTML=icon('play'))
}
async function playClipAt(idx,sequential=true){
  const ordered=orderedClips()
  if(!ordered.length)return
  const safe=Math.max(0,Math.min(ordered.length-1,idx))
  selectedClipIdx=safe
  stopTrimAudio();stopRollPlay();$('player').pause()
  const clip=ordered[safe]
  const bytes=await api.singClip(clip.id)
  if(clipAudio.src)URL.revokeObjectURL(clipAudio.src)
  clipAudio.src=URL.createObjectURL(new Blob([bytes],{type:'audio/wav'}))
  clipSeqAuto=sequential;clipSeqPlaying=true
  await clipAudio.play()
  if($('clipPlayPause'))$('clipPlayPause').innerHTML=icon('pause')
  if($('clipNow'))$('clipNow').textContent=`${safe+1}/${ordered.length} · ${clip.lyric}`
  setStatus(clip.name,`Syllable “${clip.lyric}”`)
  document.querySelectorAll('#clipList .clip-item').forEach((row,i)=>{
    row.classList.toggle('selected',i===safe)
    const btn=row.querySelector('.play')
    if(btn)btn.innerHTML=icon(i===safe?'pause':'play')
  })
}
clipAudio.onended=()=>{
  const ordered=orderedClips()
  if(clipSeqAuto&&selectedClipIdx+1<ordered.length){
    playClipAt(selectedClipIdx+1,true).catch(e=>{stopClipPlayback();problem(e)})
  }else{
    stopClipPlayback()
  }
}
$('clipPrev').onclick=()=>{
  setActiveSingingArea('clips')
  const ordered=orderedClips();if(!ordered.length)return
  selectedClipIdx=(selectedClipIdx-1+ordered.length)%ordered.length
  if(clipSeqPlaying)playClipAt(selectedClipIdx,clipSeqAuto).catch(problem)
  else drawSinging()
}
$('clipNext').onclick=()=>{
  setActiveSingingArea('clips')
  const ordered=orderedClips();if(!ordered.length)return
  selectedClipIdx=(selectedClipIdx+1)%ordered.length
  if(clipSeqPlaying)playClipAt(selectedClipIdx,clipSeqAuto).catch(problem)
  else drawSinging()
}
function toggleClipSequencePlayback(){
  const ordered=orderedClips();if(!ordered.length)return
  if(clipSeqPlaying){stopClipPlayback();return}
  playClipAt(selectedClipIdx,true).catch(problem)
}
$('clipPlayPause').onclick=()=>{setActiveSingingArea('clips');toggleClipSequencePlayback()}

function stopRollPlay(){
  cancelAnimationFrame(rollPlayRAF);rollPlayRAF=null
  if(rollPlayMode==='backing')stopTrimAudio()
  rollPlayMode=null
  if($('rollPlay'))$('rollPlay').innerHTML=icon('play')
  document.querySelectorAll('#melodyRoll .note-pill.playing').forEach(el=>el.classList.remove('playing'))
}
function validBeatGrid(grid){
  return Array.isArray(grid)&&grid.length>=2&&grid[0]===0&&
    grid.every((value,i)=>Number.isFinite(value)&&(!i||value>grid[i-1]))
}
function beatSeconds(s,beat){
  const grid=s.beatGrid
  if(!grid?.length)return beat*60/s.bpm
  const i=Math.max(0,Math.min(grid.length-2,Math.floor(beat)))
  return grid[i]+(beat-i)*(grid[i+1]-grid[i])
}
function secondsBeat(s,seconds){
  const grid=s.beatGrid
  if(!grid?.length)return seconds*s.bpm/60
  let low=0,high=grid.length-1
  while(high-low>1){
    const mid=Math.floor((high+low)/2)
    if(grid[mid]<=seconds)low=mid
    else high=mid
  }
  return low+(seconds-grid[low])/(grid[high]-grid[low])
}

function rollScale(){
  const s=song(),beatWidth=rollBeatWidth
  return {beatWidth,scale:Math.min(300,Math.max(30,s.bpm))/60*beatWidth}
}
function updateRollPlayhead(){
  const {scale}=rollScale()
  const el=document.querySelector('#melodyRoll .roll-playhead')
  if(el)el.style.left=Math.max(0,rollCursor)*scale+'px'
  if($('rollTime'))$('rollTime').textContent=rollCursor.toFixed(2)+' s'
  const active=rollPlayMode!==null
  document.querySelectorAll('#melodyRoll .note-pill').forEach(pill=>{
    const a=Number(pill.dataset.startSec),b=Number(pill.dataset.endSec)
    pill.classList.toggle('playing',active&&rollCursor>=a&&rollCursor<b)
  })
}
function startRollRAF(){
  cancelAnimationFrame(rollPlayRAF)
  const tick=()=>{
    const playerEl=$('player')
    if(rollPlayMode==='audio'&&!playerEl.paused){
      rollCursor=playerEl.currentTime
      updateRollPlayhead()
      rollPlayRAF=requestAnimationFrame(tick)
    }else if(rollPlayMode==='audio'&&playerEl.paused){
      stopRollPlay()
    }
  }
  rollPlayRAF=requestAnimationFrame(tick)
}

let selectedRollNotes=new Set(), selectedRollSong=null
function drawRoll(){
  const s=song(), roll=$('melodyRoll'), notes=s.phrases.flatMap(p=>p.notes)
  if(selectedRollSong!==s.id){selectedRollSong=s.id;selectedRollNotes.clear()}
  const singers=[...new Set(s.phrases.map(p=>p.voiceClipId||s.defaultClipId).filter(Boolean))].sort()
  const palette=['#b24420','#2866a4','#7752a0','#287c62','#aa6e18','#a43b68']
  const {beatWidth,scale}=rollScale()
  const high=Math.max(65,...notes.map(n=>n.midi+2)),low=Math.min(55,...notes.map(n=>n.midi-2))
  const height=(high-low+1)*16
  const origin=Math.max(0,s.offset||0)*scale,trim=s.backingStart||0
  const seconds=Math.max(0,(s.backingEnd??s.backingDuration??0)-trim)
  const lastEnd=notes.reduce((m,n)=>Math.max(m,n.beat+n.beats),0)
  const maxTime=Math.max(seconds,(s.offset||0)+beatSeconds(s,lastEnd)+0.5)
  const width=Math.min(100000,Math.max(512,seconds*scale,origin+beatSeconds(s,lastEnd+1)*scale))
  $('gridMode').textContent=s.beatGrid?.length?'Tracked beats':'Fixed BPM'
  $('gridMode').title=s.beatGrid?.length?'Beat lines follow the detected timing.':'Use Update tempo to track the backing.'
  roll.replaceChildren()
  for(const [start,end] of s.instrumentals||[]){
    const a=Math.max(0,start-trim),b=Math.min(seconds,end-trim)
    if(b<=a)continue
    const shade=document.createElement('div')
    Object.assign(shade.style,{position:'absolute',pointerEvents:'none',left:a*scale+'px',
      top:'0',height:'100%',width:(b-a)*scale+'px',background:'rgba(245,158,11,.24)'})
    roll.append(shade)
  }
  roll.style.width=width+'px';roll.style.height=height+54+'px'
  roll.style.backgroundImage=s.beatGrid?.length?'linear-gradient(#47382712 1px,transparent 1px)':''
  if(s.beatGrid?.length){
    const count=Math.ceil(secondsBeat(s,(width-origin)/scale))
    for(let beat=0;beat<=count;beat++){
      const line=document.createElement('div')
      Object.assign(line.style,{position:'absolute',top:'0',bottom:'0',width:'1px',pointerEvents:'none',
        left:origin+beatSeconds(s,beat)*scale+'px',background:beat%4?'#47382720':'#47382750'})
      roll.append(line)
    }
  }
  roll.style.backgroundSize=`${beatWidth}px 16px`
  roll.style.backgroundPosition=origin+'px 0'
  if($('rollZoomReset'))$('rollZoomReset').textContent=Math.round(beatWidth/64*100)+'%'
  if($('rollZoomOut'))$('rollZoomOut').disabled=beatWidth<=ROLL_ZOOMS[0]
  if($('rollZoomIn'))$('rollZoomIn').disabled=beatWidth>=ROLL_ZOOMS[ROLL_ZOOMS.length-1]
  const canPlay=!!s.lastFolder||!!backingDecoded
  if($('rollPlay'))$('rollPlay').disabled=!canPlay

  const sources=s.lastNoteSources||[]
  for(const [idx,n] of notes.entries()){
    const block=document.createElement('button'),label=document.createElement('span')
    block.type='button';block.className='note-pill'
    const phrase=s.phrases.find(p=>p.notes.includes(n)), singer=phrase?.voiceClipId||s.defaultClipId
    block.style.backgroundColor=palette[Math.max(0,singers.indexOf(singer))%palette.length]
    if(selectedRollNotes.has(n.id))block.style.outline='2px solid white'
    const startSec=Math.max(0,s.offset||0)+beatSeconds(s,n.beat)
    block.dataset.startSec=String(startSec)
    block.dataset.endSec=String(Math.max(0,s.offset||0)+beatSeconds(s,n.beat+n.beats))
    const textSpan=document.createElement('span');textSpan.textContent=midiName(n.midi)
    const resize=document.createElement('span');resize.className='note-resize';resize.title='Drag right edge to resize length'
    block.append(textSpan,resize)
    const srcText=sources[idx]?` · ${sourceLabel(sources[idx])}`:''
    block.title=n.lyric+' · '+midiName(n.midi)+' · Beat '+n.beat+' · '+n.beats+' beats'+srcText
    label.className='note-lyric';label.textContent=n.lyric
    const place=(beat,beats,midi)=>{
      const w=Math.max(16,(beatSeconds(s,beat+beats)-beatSeconds(s,beat))*scale-2)
      block.style.width=label.style.width=w+'px'
      block.style.left=label.style.left=origin+beatSeconds(s,beat)*scale+'px'
      block.style.top=(high-midi)*16+'px';label.style.top=height+'px'
      textSpan.textContent=midiName(midi)
    }
    place(n.beat,n.beats,n.midi)
    resize.onpointerdown=e=>{
      if(e.button!==0)return
      e.stopPropagation();e.preventDefault()
      resize.setPointerCapture(e.pointerId)
      let beats=n.beats
      resize.onpointermove=ev=>{
        beats=Math.max(0.25,Math.round((secondsBeat(s,beatSeconds(s,n.beat+n.beats)+(ev.clientX-e.clientX)/scale)-n.beat)*4)/4)
        place(n.beat,beats,n.midi)
      }
      resize.onpointerup=()=>{resize.onpointermove=null;n.beats=beats;n.userEdited=true;drawPhrases();save()}
      resize.onpointercancel=drawRoll
    }
    block.onpointerdown=e=>{
      if(e.button!==0||e.target===resize)return
      if(e.metaKey||e.ctrlKey){
        if(selectedRollNotes.has(n.id))selectedRollNotes.delete(n.id);else selectedRollNotes.add(n.id)
        drawRoll();return
      }
      if(!selectedRollNotes.has(n.id))selectedRollNotes=new Set([n.id])
      const moving=notes.filter(x=>selectedRollNotes.has(x.id))
      block.setPointerCapture(e.pointerId)
      let db=0,dm=0
      block.onpointermove=ev=>{
        db=Math.max(-Math.min(...moving.map(x=>x.beat)),Math.round((secondsBeat(s,beatSeconds(s,n.beat)+(ev.clientX-e.clientX)/scale)-n.beat)*4)/4)
        dm=Math.min(81-Math.max(...moving.map(x=>x.midi)),Math.max(40-Math.min(...moving.map(x=>x.midi)),-Math.round((ev.clientY-e.clientY)/16)))
        place(n.beat+db,n.beats,n.midi+dm)
      }
      block.onpointerup=()=>{block.onpointermove=null;for(const x of moving){x.beat+=db;x.midi+=dm;if(db||dm)x.userEdited=true}if(db||dm)s.lastNoteSources=null;drawPhrases();save()}
      block.onpointercancel=drawRoll
    }
    roll.append(block,label)
  }
  if(backingDecoded&&seconds>0){
    const strip=document.createElement('canvas')
    strip.width=Math.min(8000,Math.ceil(seconds*scale));strip.height=34
    strip.style.width=seconds*scale+'px'
    const samples=sliceAudioView(backingDecoded,trim,trim+seconds).getChannelData(0)
    wave(strip,samples)
    strip.onclick=e=>{
      const r=roll.getBoundingClientRect()
      rollCursor=Math.max(0,Math.min(maxTime,(e.clientX-r.left)/scale))
      if(rollPlayMode==='audio')$('player').currentTime=rollCursor
      updateRollPlayhead()
    }
    roll.append(strip)
  }
  const head=document.createElement('div');head.className='roll-playhead'
  head.style.left=Math.max(0,rollCursor)*scale+'px'
  const knob=document.createElement('button');knob.type='button';knob.className='roll-playhead-knob'
  knob.setAttribute('aria-label','Melody playhead. Use left and right arrow keys to move.')
  knob.onpointerdown=e=>{
    if(e.button!==0)return
    e.stopPropagation();e.preventDefault()
    knob.setPointerCapture(e.pointerId)
    knob.onpointermove=ev=>{
      const r=roll.getBoundingClientRect()
      rollCursor=Math.max(0,Math.min(maxTime,(ev.clientX-r.left)/scale))
      if(rollPlayMode==='audio')$('player').currentTime=rollCursor
      updateRollPlayhead()
    }
    knob.onpointerup=()=>{knob.onpointermove=null;announce(`Playhead at ${rollCursor.toFixed(2)} seconds`)}
    knob.onpointercancel=()=>{knob.onpointermove=null}
  }
  knob.onkeydown=e=>{
    if(e.key!=='ArrowLeft'&&e.key!=='ArrowRight')return
    e.preventDefault()
    rollCursor=Math.max(0,Math.min(maxTime,rollCursor+(e.key==='ArrowRight'?0.1:-0.1)))
    if(rollPlayMode==='audio')$('player').currentTime=rollCursor
    updateRollPlayhead()
    announce(`Playhead at ${rollCursor.toFixed(2)} seconds`)
  }
  head.append(knob);roll.append(head)
  updateRollPlayhead()
}

function stepRollZoom(dir){
  let best=0
  for(let i=1;i<ROLL_ZOOMS.length;i++)if(Math.abs(ROLL_ZOOMS[i]-rollBeatWidth)<Math.abs(ROLL_ZOOMS[best]-rollBeatWidth))best=i
  const next=Math.max(0,Math.min(ROLL_ZOOMS.length-1,best+dir))
  rollBeatWidth=ROLL_ZOOMS[next];drawRoll()
}
$('rollZoomOut').onclick=()=>stepRollZoom(-1)
$('rollZoomIn').onclick=()=>stepRollZoom(1)
$('rollZoomReset').onclick=()=>{rollBeatWidth=64;drawRoll()}
$('rollViewport').addEventListener('wheel',e=>{
  if(!e.ctrlKey)return
  e.preventDefault()
  const vp=$('rollViewport'),rect=vp.getBoundingClientRect()
  const anchorX=vp.scrollLeft+(e.clientX-rect.left)
  const oldW=rollBeatWidth
  const nextW=Math.max(32,Math.min(160,oldW*Math.exp(-e.deltaY*0.01)))
  if(Math.abs(nextW-oldW)<0.1)return
  rollBeatWidth=nextW
  drawRoll()
  vp.scrollLeft=Math.max(0,anchorX*(nextW/oldW)-(e.clientX-rect.left))
},{passive:false})
$('rollPlay').onclick=async()=>{
  if(rollPlayMode==='audio'){
    $('player').pause();stopRollPlay();return
  }
  if(rollPlayMode==='backing'){
    stopRollPlay();return
  }
  const s=song()
  if(s.lastFolder){
    const bytes=await api.singAudio(s.lastFolder,'mix')
    setAudio($('player'),new Blob([bytes],{type:'audio/wav'}))
    $('player').hidden=false
    const start=rollCursor>=(s.lastSeconds||0)-0.05?0:rollCursor
    rollCursor=start
    $('player').currentTime=start
    await $('player').play()
    rollPlayMode='audio';$('rollPlay').innerHTML=icon('pause')
    setStatus(`${s.title||'Untitled song'} (Mix)`,'Singing take')
    startRollRAF()
  }else if(backingDecoded){
    stopTrimAudio();ref.pause();$('player').pause()
    if(!trimAudioCtx||trimAudioCtx.state==='closed')trimAudioCtx=new AudioContext()
    trimAudioCtx.resume().catch(()=>{})
    const trim=s.backingStart||0,end=(s.backingEnd??backingDecoded.duration)
    const startSec=Math.min(end-0.05,Math.max(trim,trim+rollCursor))
    const dur=Math.max(0.05,end-startSec)
    const src=trimAudioCtx.createBufferSource()
    src.buffer=backingDecoded;src.connect(trimAudioCtx.destination)
    const t0=trimAudioCtx.currentTime
    trimSource=src;rollPlayMode='backing';$('rollPlay').innerHTML=icon('pause')
    activeTrimPlay={onStop:()=>{cancelAnimationFrame(rollPlayRAF);rollPlayMode=null;if($('rollPlay'))$('rollPlay').innerHTML=icon('play')}}
    src.onended=()=>{if(trimSource===src)stopTrimAudio()}
    src.start(0,startSec,dur)
    const tick=()=>{
      if(trimSource!==src||!trimAudioCtx)return
      rollCursor=Math.min(end-trim,(startSec-trim)+(trimAudioCtx.currentTime-t0))
      updateRollPlayhead()
      rollPlayRAF=requestAnimationFrame(tick)
    }
    rollPlayRAF=requestAnimationFrame(tick)
  }
}

function drawSongSteps(){
  const host=$('songSteps')
  if(!host||!data)return
  const s=song(),sd=singingData()
  const prevFp=songMixFingerprints.get(s.id)
  const isOutdated=Boolean(s.lastFolder&&prevFp&&prevFp!==songFingerprint(s))
  const {steps,nextIndex}=computeSongStepState({
    hasBacking:Boolean(s.backingFile),
    hasSinger:Boolean(data.voices.length||sd.clips.length),
    hasWords:songHasWords(s),
    hasMix:Boolean(s.lastFolder),
    isOutdated
  })
  const list=document.createElement('div');list.className='song-steps-list'
  steps.forEach((st,i)=>{
    const item=document.createElement('span')
    item.className='song-step'+(st.done?' done':(i===nextIndex?' next':''))
    item.setAttribute('aria-label',`Step ${i+1}, ${st.label}, ${st.done?'done':'to do'}`)
    const mark=document.createElement('span');mark.className='step-mark';mark.setAttribute('aria-hidden','true')
    mark.textContent=st.done?'✓':String(i+1)
    item.append(mark,document.createTextNode(st.label))
    list.append(item)
  })
  const nextRow=document.createElement('div');nextRow.className='song-steps-next'
  const addBtn=(label,fn,disabled=false)=>{
    const b=document.createElement('button');b.type='button';b.className='light compact-btn';b.textContent=label
    b.disabled=disabled;b.onclick=fn;nextRow.append(b)
  }
  const addNote=text=>{const sp=document.createElement('span');sp.textContent=text;nextRow.append(sp)}
  if(nextIndex===0){
    addBtn('Import backing…',()=>$('importBacking').click())
    addNote('Start with the instrumental you want to sing over.')
  }else if(nextIndex===1){
    addBtn('Record a voice…',()=>openGuidedModal())
    addNote('Karaoke mode walks you through it.')
  }else if(nextIndex===2){
    addNote('Type the words in Lyrics below, one line per phrase.')
  }else if(nextIndex===3){
    addBtn('Render mix',()=>$('renderMix').click(),singRendering)
    addNote(singRendering?'Working on it…':'New words are fitted to notes for you.')
  }else{
    if(s.lastFolder)addBtn('Play mix',()=>playSingStem('mix'))
    addNote('Your song is ready. Change anything below and render again.')
  }
  host.replaceChildren(list,nextRow)
}

function refreshScoreWarning(){
  drawRoll()
  updateMixOutdatedBadge()
  drawSongSteps()
  const s=song(),box=$('scoreWarning')
  if(!songHasWords(s)){
    box.replaceChildren();box.hidden=true;return
  }
  const msg=validateScore(s).replace(/Use Fit timing\./g,'Press Fix timing.')
  const risky=[...new Set(s.phrases.flatMap(p=>p.notes.map(n=>({text:String(n.lyric||'').trim(),singer:p.voiceClipId||s.defaultClipId||null}))).filter(({text,singer})=>text&&/[a-zа-яё]/i.test(text)&&!/[aeiouyаеиоуыэюяё]/i.test(text)&&!singingData().clips.some(c=>(c.singerId||null)===singer&&String(c.lyric||'').trim().toLowerCase()===text.toLowerCase())).map(x=>x.text))]
  const advice=risky.length?'Check before rendering: '+risky.join(', ')+' may lack a vowel. Join each with a neighboring syllable that contains one.':''
  const combined=[msg,advice].filter(Boolean).join(' ')
  if(!combined){box.replaceChildren();box.hidden=true;return}
  const span=document.createElement('span');span.className='inline-warning-text';span.textContent=combined
  box.replaceChildren(span)
  if(msg&&s.backingFile){
    const fix=document.createElement('button');fix.type='button';fix.className='light compact-btn'
    fix.textContent='Fix timing';fix.disabled=singRendering
    fix.onclick=()=>fitPhraseTiming(null)
    box.append(fix)
  }
  box.hidden=false
}

function refreshLyricsTargetUI(){
  const s=song(),sel=$('lyricsTarget'),hint=$('lyricsTargetHint')
  if(!sel)return
  if(s.phrases.length<=1){
    sel.hidden=true;if(hint)hint.hidden=true;lyricsTargetPhrase='all';return
  }
  sel.hidden=false
  if(lyricsTargetPhrase!=='all'&&Number(lyricsTargetPhrase)>=s.phrases.length){
    lyricsTargetPhrase=String(s.phrases.length-1)
  }
  sel.replaceChildren(new Option('All phrases','all'),...s.phrases.map((_,i)=>new Option(`Phrase ${i+1}`,String(i))))
  sel.value=lyricsTargetPhrase
  if(hint){
    hint.hidden=lyricsTargetPhrase==='all'
    hint.textContent=lyricsTargetPhrase==='all'?'':`Fit lyrics applies to Phrase ${Number(lyricsTargetPhrase)+1} only.`
  }
}
$('lyricsTarget').onchange=e=>{lyricsTargetPhrase=e.target.value;refreshLyricsTargetUI()}

function drawInstrumentals(){
  const s=song(),regions=s.instrumentals||[]
  $('instrumentalPanel').hidden=!s.backingFile
  $('suggestAreas').disabled=!!regions.length||singRendering
  $('clearAreas').disabled=!regions.length
  $('instrumentalAreas').replaceChildren(...regions.map(area=>{
    const row=document.createElement('div')
    row.className='row'
    for(const [i,label] of ['From','to'].entries()){
      const input=document.createElement('input')
      input.type='number';input.min=0;input.step='any';input.value=+area[i].toFixed(3)
      input.style.width='95px';input.setAttribute('aria-label',label+' seconds')
      input.onchange=()=>{
        if(!input.value||!input.validity.valid){input.value=area[i];return}
        area[i]=Number(input.value);drawRoll();save()
      }
      row.append(label,input)
    }
    const go=document.createElement('button'),remove=document.createElement('button')
    go.textContent='Go to start';go.className=remove.className='light compact-btn'
    go.onclick=()=>{rollCursor=Math.max(0,area[0]-(s.backingStart||0));drawRoll()}
    remove.textContent='Remove'
    remove.onclick=()=>setAreas(regions.filter(other=>other!==area))
    row.append('s',go,remove)
    return row
  }))
}
function setAreas(areas){
  song().instrumentals=areas
  drawInstrumentals();drawRoll();save()
}
$('clearAreas').onclick=()=>setAreas([])
$('addArea').onclick=()=>{
  const s=song(),end=s.backingEnd??s.backingDuration
  if(!end)return problem('Wait for the backing to load.')
  const start=Math.min(end-.1,(s.backingStart||0)+rollCursor)
  setAreas([...(s.instrumentals||[]),[start,Math.min(end,start+4)].map(t=>+t.toFixed(3))])
}
$('suggestAreas').onclick=()=>fitPhraseTiming(null,true,true).catch(e=>problem(e.message))

async function fitPhraseTiming(phraseIndex,matchBacking=false,suggestOnly=false){
  const s=song()
  if(!s.backingFile)return problem('Import a backing track first.')
  const snapshot=JSON.stringify(s)
  const seconds=(s.backingEnd??s.backingDuration)-(s.backingStart??0)
  if(!(seconds>0))return problem("Wait for the backing track to load and check its trim.")
  const req={bpm:s.bpm,offset:s.offset??0,beatGrid:s.beatGrid,seconds,phrases:s.phrases}
  if(phraseIndex!=null)req.phraseIndex=phraseIndex
  if(matchBacking)Object.assign(req,{matchBacking,suggestOnly,instrumentals:s.instrumentals||[],backingFile:s.backingFile,backingStart:s.backingStart||0})
  const result=await api.singTiming(req)
  if(song()!==s||JSON.stringify(s)!==snapshot)return
  if(suggestOnly){
    if(!result.instrumentals.length)return problem('No clear quiet sections. Add a region at the playhead.')
    return setAreas(result.instrumentals.map(pair=>pair.map(t=>+t.toFixed(3))))
  }
  if(matchBacking){
    if(!confirm(`Apply ${result.bpm} BPM and spread vocals from ${result.entrance} to ${result.finish} s across the backing? This replaces manual timing and rests. Pitches and singers stay unchanged.`))return
    Object.assign(s,{bpm:result.bpm,offset:result.offset,beatGrid:result.beatGrid,phrases:result.phrases})
    drawSinging();save();return
  }
  if(phraseIndex!=null&&result.phrases[phraseIndex]&&s.phrases[phraseIndex]){
    s.phrases[phraseIndex].notes=result.phrases[phraseIndex].notes
  }else{
    s.phrases=result.phrases
  }
  drawPhrases();save()
}

const HARMONY_KEYS=['C','C#','D','D#','E','F','F#','G','G#','A','A#','B'].flatMap(pc=>[`${pc} major`,`${pc} minor`])
function drawHarmonyControls(){
  const s=song()
  const hasHarmony=Boolean(s.keyName)
  $('createMelody').disabled=singRendering||!s.backingFile||!s.lyrics?.trim()
  $('tryAnotherMelody').hidden=!hasHarmony
  $('tryAnotherMelody').disabled=singRendering||!s.backingFile||!s.lyrics?.trim()
  $('previewMelody').hidden=!hasHarmony&&!s.phrases.some(p=>p.notes.some(n=>String(n.lyric||'').trim()))
  $('previewMelody').disabled=singRendering||!s.backingFile||!s.phrases.some(p=>p.notes.length)
  $('harmonyRow').hidden=!hasHarmony
  if(hasHarmony){
    const sel=$('songKey')
    if(!sel.options.length)sel.replaceChildren(...HARMONY_KEYS.map(k=>new Option(k,k)))
    sel.value=HARMONY_KEYS.includes(s.keyName)?s.keyName:'C major'
    $('songChords').value=s.chordsText||''
  }
}

function drawPhrases(){
  const s=song(),sd=singingData()
  refreshLyricsTargetUI()
  drawHarmonyControls()
  let flatIdx=0
  $('phraseList').replaceChildren(...s.phrases.map((phrase,pIdx)=>{
    const card=document.createElement('div');card.className='phrase-card'
    const head=document.createElement('div');head.className='phrase-head'
    const grip=document.createElement('span');grip.className='drag-handle';grip.textContent='⋮⋮'
    grip.title='Drag phrase to reorder'
    grip.onpointerdown=()=>{card.draggable=true}
    grip.onpointerup=()=>{card.draggable=false}
    card.ondragstart=e=>{
      if(e.dataTransfer.getData('text/plain'))return
      e.dataTransfer.effectAllowed='move';e.dataTransfer.setData('text/plain','phrase:'+phrase.id)
    }
    card.ondragend=()=>{card.draggable=false;document.querySelectorAll('.drag-over').forEach(el=>el.classList.remove('drag-over'))}
    card.ondragover=e=>{if(e.dataTransfer.types.includes('text/plain')){e.preventDefault();card.classList.add('drag-over')}}
    card.ondragleave=e=>{if(!card.contains(e.relatedTarget))card.classList.remove('drag-over')}
    card.ondrop=e=>{
      e.preventDefault();card.classList.remove('drag-over')
      const payload=e.dataTransfer.getData('text/plain')
      if(payload.startsWith('phrase:')){
        const fromId=payload.slice(7)
        const fromIdx=s.phrases.findIndex(p=>p.id===fromId)
        if(fromIdx>=0&&fromIdx!==pIdx){
          s.phrases=reorderPhrasesLocal(s.phrases,fromIdx,pIdx)
          s.lastNoteSources=null;drawPhrases();save()
        }
      }else if(payload.startsWith('note:')){
        const parts=payload.split(':')
        if(parts.length===3){
          const fromP=s.phrases.findIndex(p=>p.id===parts[1])
          const fromN=fromP>=0?s.phrases[fromP].notes.findIndex(n=>n.id===parts[2]):-1
          if(fromP>=0&&fromN>=0){
            moveSongNoteLocal(s.phrases,fromP,fromN,pIdx,s.phrases[pIdx].notes.length)
            s.lastNoteSources=null;drawPhrases();save()
          }
        }
      }
    }

    const collapsed=!expandedPhrases.has(phrase.id)
    const collapseBtn=document.createElement('button');collapseBtn.type='button';collapseBtn.className='small'
    collapseBtn.textContent=collapsed?'▸':'▾'
    collapseBtn.setAttribute('aria-label',`${collapsed?'Expand':'Collapse'} phrase ${pIdx+1}`)
    collapseBtn.onclick=()=>{if(collapsed)expandedPhrases.add(phrase.id);else expandedPhrases.delete(phrase.id);drawPhrases()}

    const title=document.createElement('strong');title.textContent='Phrase '+(pIdx+1);title.style.marginRight='0'
    const summary=document.createElement('span');summary.className='phrase-summary'
    if(collapsed){
      const text=phrase.notes.map(n=>n.lyric).filter(Boolean).join(' ')
      summary.textContent=`${phrase.notes.length} note${phrase.notes.length===1?'':'s'}${text?' · '+text:''}`
    }

    const vSel=document.createElement('select');vSel.setAttribute('aria-label',`Voice for phrase ${pIdx+1}`)
    vSel.append(new Option('Default singer',''))
    for(const sg of allSingers())vSel.append(new Option(singerLabel(sg),sg.id))
    vSel.value=(phrase.voiceClipId&&allSingers().some(sg=>sg.id===phrase.voiceClipId))?phrase.voiceClipId:''
    vSel.onchange=()=>{phrase.voiceClipId=vSel.value||null;save()}

    const fitPBtn=document.createElement('button');fitPBtn.type='button';fitPBtn.className='small';fitPBtn.textContent='Fit timing'
    fitPBtn.disabled=!s.backingFile||singRendering
    fitPBtn.onclick=()=>fitPhraseTiming(pIdx)

    const addNoteBtn=document.createElement('button');addNoteBtn.type='button';addNoteBtn.className='small';addNoteBtn.textContent='+ Note'
    addNoteBtn.onclick=()=>{
      expandedPhrases.add(phrase.id)
      const lastEnd=phrase.notes.reduce((m,n)=>Math.max(m,Number(n.beat)+Number(n.beats)),0)
      const lastMidi=phrase.notes.at(-1)?.midi??60
      phrase.notes.push({id:uid(),beat:lastEnd,beats:1,midi:lastMidi,lyric:''})
      s.lastNoteSources=null
      drawPhrases();save()
    }
    const delPhrase=document.createElement('button');delPhrase.type='button';delPhrase.className='small';delPhrase.innerHTML=icon('trash')
    delPhrase.setAttribute('aria-label',`Remove phrase ${pIdx+1}`)
    delPhrase.disabled=s.phrases.length<=1
    delPhrase.onclick=()=>{
      if(!confirm('Remove this phrase and its syllables?'))return
      s.phrases.splice(pIdx,1);s.lastNoteSources=null
      if(lyricsTargetPhrase!=='all'&&Number(lyricsTargetPhrase)>=s.phrases.length){
        lyricsTargetPhrase=s.phrases.length>1?String(s.phrases.length-1):'all'
      }
      drawPhrases();save()
    }
    head.append(grip,collapseBtn,title,summary,vSel,fitPBtn,addNoteBtn,delPhrase)
    card.append(head)

    if(!collapsed){
      for(const [nIdx,note] of phrase.notes.entries()){
        const srcCode=s.lastNoteSources?.[flatIdx++]
        const row=document.createElement('div');row.className='note-row'
        const nGrip=document.createElement('span');nGrip.className='drag-handle';nGrip.textContent='⋮⋮'
        nGrip.title='Drag syllable note to reorder or move across phrases'
        nGrip.style.paddingBottom='6px'
        nGrip.onpointerdown=e=>{e.stopPropagation();row.draggable=true}
        nGrip.onpointerup=()=>{row.draggable=false}
        row.ondragstart=e=>{e.stopPropagation();e.dataTransfer.effectAllowed='move';e.dataTransfer.setData('text/plain',`note:${phrase.id}:${note.id}`)}
        row.ondragend=()=>{row.draggable=false;document.querySelectorAll('.drag-over').forEach(el=>el.classList.remove('drag-over'))}
        row.ondragover=e=>{if(e.dataTransfer.types.includes('text/plain')){e.preventDefault();e.stopPropagation();row.classList.add('drag-over')}}
        row.ondragleave=()=>row.classList.remove('drag-over')
        row.ondrop=e=>{
          const payload=e.dataTransfer.getData('text/plain')
          if(!payload.startsWith('note:'))return
          e.preventDefault();e.stopPropagation();row.classList.remove('drag-over')
          const parts=payload.split(':')
          if(parts.length!==3)return
          const fromP=s.phrases.findIndex(p=>p.id===parts[1])
          const fromN=fromP>=0?s.phrases[fromP].notes.findIndex(n=>n.id===parts[2]):-1
          if(fromP<0||fromN<0||(fromP===pIdx&&fromN===nIdx))return
          moveSongNoteLocal(s.phrases,fromP,fromN,pIdx,nIdx)
          s.lastNoteSources=null;drawPhrases();save()
        }

        const makeNum=(lbl,val,step,cb)=>{
          const wrap=document.createElement('div');const l=document.createElement('label');l.textContent=lbl
          const inp=document.createElement('input');inp.type='number';inp.step=step;inp.value=val
          inp.oninput=()=>{cb(Number(inp.value));note.userEdited=true;refreshScoreWarning();save()}
          wrap.append(l,inp);return wrap
        }
        const pWrap=document.createElement('div');const pLbl=document.createElement('label');pLbl.textContent='Pitch'
        const pSel=document.createElement('select')
        for(let m=40;m<=81;m++)pSel.append(new Option(`${midiName(m)} (${m})`,m))
        pSel.value=note.midi
        pSel.onchange=()=>{note.midi=Number(pSel.value);note.userEdited=true;drawRoll();save()}
        pWrap.append(pLbl,pSel)

        const lWrap=document.createElement('div');const lLbl=document.createElement('label');lLbl.textContent='Lyric syllable'
        const lCell=document.createElement('div');lCell.className='note-lyric-cell'
        const lInp=document.createElement('input');lInp.value=note.lyric;lInp.placeholder='ah'
        lInp.oninput=()=>{note.lyric=lInp.value;refreshScoreWarning();save()}
        lCell.append(lInp)
        if(srcCode){
          const badge=document.createElement('span')
          const personal=srcCode==='clip'||srcCode==='recording'
          badge.className='source-badge '+(personal?'personal':'tts')
          badge.textContent=sourceLabel(srcCode)
          badge.setAttribute('aria-label','Audio source: '+sourceLabel(srcCode))
          lCell.append(badge)
        }
        lWrap.append(lLbl,lCell)

        const rm=document.createElement('button');rm.type='button';rm.className='small';rm.textContent='×'
        rm.setAttribute('aria-label','Remove note');rm.disabled=phrase.notes.length<=1
        rm.onclick=()=>{if(!confirm("Remove this syllable?"))return;phrase.notes.splice(nIdx,1);s.lastNoteSources=null;drawPhrases();save()}

        row.append(
          nGrip,
          makeNum('Beat',note.beat,'0.25',v=>note.beat=v),
          makeNum('Length',note.beats,'0.25',v=>note.beats=v),
          pWrap,lWrap,rm
        )
        card.append(row)
      }
    }else{
      flatIdx+=phrase.notes.length
    }
    return card
  }))
  refreshScoreWarning()
}

$('songSelect').onchange=e=>{stopRollPlay();rollCursor=0;singingData().current=Number(e.target.value);drawSinging();save()}
$('newSong').onclick=()=>{
  const sd=singingData()
  sd.songs.push({id:uid(),title:'',bpm:90,offset:0,backingFile:null,backingName:'',backingDuration:0,backingStart:0,backingEnd:null,backingGain:0.7,vocalGain:1.0,defaultClipId:allSingers()[0]?.id||null,phrases:[{id:uid(),voiceClipId:null,notes:[{id:uid(),beat:0,beats:1,midi:60,lyric:''}]}],lastFolder:null,lastSeconds:0})
  sd.current=sd.songs.length-1;drawSinging();$('songTitle').focus();save()
}
$('deleteSong').onclick=()=>{
  const sd=singingData()
  if(!confirm('Delete this song from Studio? Exported files stay where they are.'))return
  sd.songs.splice(sd.current,1)
  if(!sd.songs.length)sd.current=0
  else sd.current=Math.min(sd.current,sd.songs.length-1)
  drawSinging();save()
}
$('songTitle').oninput=e=>{song().title=e.target.value;$('songSelect').selectedOptions[0].textContent=song().title||'Untitled song';save()}
const previousTempo=new Map()
function refreshTempoControls(s){
  $('updateTempo').disabled=!s.backingFile
  $('halfTempo').disabled=s.bpm<60
  $('doubleTempo').disabled=s.bpm>150
  $('undoTempo').hidden=!previousTempo.has(s.id)
}
async function changeTempo(factor){
  const s=song(),snapshot=JSON.stringify(s)
  const timing={bpm:s.bpm,offset:s.offset||0,beatGrid:s.beatGrid}
  const seconds=(s.backingEnd??s.backingDuration)-s.backingStart
  const request=factor?{tempoFactor:factor}:{gridOnly:true,backingFile:s.backingFile,backingStart:s.backingStart}
  const result=await api.singTiming({...timing,seconds,...request})
  if(song()!==s||JSON.stringify(s)!==snapshot)return
  if(!factor&&!confirm(`Update to ${result.bpm} BPM and use tracked beats? Note times will change. You can undo this.`))return
  previousTempo.set(s.id,timing)
  Object.assign(s,result)
  drawSinging();save()
}
$('updateTempo').onclick=()=>changeTempo()
$('halfTempo').onclick=()=>changeTempo(.5)
$('doubleTempo').onclick=()=>changeTempo(2)
$('undoTempo').onclick=()=>{
  const s=song()
  Object.assign(s,previousTempo.get(s.id))
  previousTempo.delete(s.id)
  drawSinging();save()
}
$('songBpm').oninput=e=>{
  const s=song()
  s.bpm=Number(e.target.value);s.beatGrid=undefined
  previousTempo.delete(s.id)
  refreshTempoControls(s);refreshScoreWarning();save()
}
$('songOffset').oninput=e=>{song().offset=Number(e.target.value);refreshScoreWarning();save()}
$('defaultSinger').onchange=e=>{
  if(e.target.value===NEW_SINGER_VALUE){
    const prev=song().defaultClipId||''
    e.target.value=allSingers().some(x=>x.id===prev)?prev:''
    openClipModal('record',null,true)
    return
  }
  song().defaultClipId=e.target.value;save()
}
$('lyrics').oninput=e=>{song().lyrics=e.target.value;drawHarmonyControls();refreshScoreWarning();save()}
async function fitLyrics(targetOverride=null){
  const s=song(),text=s.lyrics
  if(!text?.trim())return problem('Enter lyrics first.')
  const target=targetOverride!=null?targetOverride:(s.phrases.length>1&&lyricsTargetPhrase!=='all'?Number(lyricsTargetPhrase):null)
  const targetPhrases=target!=null&&s.phrases[target]
    ? [{voice:s.phrases[target].voiceClipId,notes:s.phrases[target].notes}]
    : s.phrases.map(p=>({voice:p.voiceClipId,notes:p.notes}))
  const defaultMidi=target!=null&&s.phrases[target]?.notes?.[0]?.midi!=null
    ? s.phrases[target].notes[0].midi
    : (s.suggestedPitch??s.phrases[0]?.notes[0]?.midi??60)
  const result=await api.singLyrics({text,phrases:targetPhrases,midi:defaultMidi})
  if(song()!==s||s.lyrics!==text)return false
  if(target!=null&&s.phrases[target]){
    const prevEnd=target>0
      ? Math.max(...s.phrases[target-1].notes.map(n=>Number(n.beat)+Number(n.beats)))+0.5
      : 0
    const existingStart=Math.min(...s.phrases[target].notes.map(n=>Number(n.beat)||0),prevEnd)
    let cursor=target>0?Math.max(prevEnd,existingStart):existingStart
    const existingCount=s.phrases[target].notes.length
    const flatRaw=result.phrases.flatMap(p=>p.notes||[])
    const notes=flatRaw.map((n,i)=>{
      const beats=Number(n.beats)||1
      const beat=i<existingCount?(Number(n.beat)??cursor):cursor
      cursor=Math.max(cursor,beat+beats)
      return {id:uid(),beat,beats,midi:Number(n.midi)||defaultMidi,lyric:String(n.lyric||'')}
    })
    if(notes.length){
      s.phrases[target].notes=notes
      s.phrases[target].lyrics=text
    }
  }else{
    const lines=text.split(/\r?\n/).map(l=>l.trim()).filter(Boolean)
    s.phrases=result.phrases.map((p,i)=>({id:uid(),voiceClipId:p.voice||null,lyrics:lines[i]||null,notes:p.notes.map(n=>({...n,id:uid()}))}))
  }
  s.fittedLyrics=text
  s.lastNoteSources=null
  drawPhrases();save()
  return true
}
$('fitLyrics').onclick=()=>fitLyrics()
async function composeSongMelody({tryAnother=false,keyOverride=null,chordsOverride=null}={}){
  const s=song(),text=s.lyrics
  if(!s.backingFile)return problem('Import a backing track first.')
  if(!text?.trim())return problem('Enter lyrics first, one line per phrase.')
  const variation=tryAnother?((s.melodyVariation||0)+1):(s.melodyVariation||0)
  const snapshot=JSON.stringify(s)
  setStatus('Creating melody…','Analyzing key, chords and syllable rhythm')
  const res=await api.singCompose({
    backingFile:s.backingFile,
    backingStart:Number(s.backingStart||0),
    backingEnd:s.backingEnd!=null&&s.backingEnd>(s.backingStart||0)?Number(s.backingEnd):null,
    bpm:Number(s.bpm)||90,
    offset:Number(s.offset||0),
    beatGrid:s.beatGrid,
    text,
    midi:s.suggestedPitch??s.phrases[0]?.notes[0]?.midi??64,
    variation,
    key:keyOverride??s.keyName??null,
    chords:chordsOverride??null,
    instrumentals:s.instrumentals||[],
    existingPhrases:s.phrases.map(p=>({voice:p.voiceClipId,notes:p.notes}))
  })
  if(song()!==s||JSON.stringify(s)!==snapshot)return problem('Song changed during melody creation. Try again.')
  s.phrases=res.phrases.map(p=>({
    id:uid(),
    voiceClipId:p.voice||null,
    lyrics:p.lyrics||null,
    notes:p.notes.map(n=>({id:uid(),beat:n.beat,beats:n.beats,midi:n.midi,lyric:n.lyric,userEdited:!!n.userEdited}))
  }))
  if(s.bpm!==res.bpm||s.offset!==res.offset||!s.beatGrid?.length){
    previousTempo.set(s.id,{bpm:s.bpm,offset:s.offset,beatGrid:s.beatGrid})
  }
  s.bpm=res.bpm;s.offset=res.offset;s.beatGrid=res.beatGrid
  s.keyName=res.key;s.chordsText=res.chordText;s.melodyVariation=res.variation
  s.fittedLyrics=text;s.lastNoteSources=null
  $('songBpm').value=s.bpm;$('songOffset').value=s.offset
  drawSinging();await save()
  setStatus(`${res.key} · ${res.chordText}`,'Melody ready — preview tune or edit notes')
}
$('createMelody').onclick=()=>composeSongMelody({tryAnother:false,keyOverride:'',chordsOverride:''})
$('tryAnotherMelody').onclick=()=>composeSongMelody({tryAnother:true})
$('songKey').onchange=e=>composeSongMelody({tryAnother:false,keyOverride:e.target.value,chordsOverride:''})
$('applyChords').onclick=()=>composeSongMelody({tryAnother:false,keyOverride:$('songKey').value,chordsOverride:$('songChords').value})
$('previewMelody').onclick=async()=>{
  const s=song()
  if(!s.backingFile||!s.phrases.some(p=>p.notes.length))return
  setStatus('Preparing tune preview…','Synthesizing melody tones over backing')
  const bytes=await api.singMelodyPreview({
    backingFile:s.backingFile,
    backingStart:Number(s.backingStart||0),
    backingEnd:s.backingEnd!=null&&s.backingEnd>(s.backingStart||0)?Number(s.backingEnd):null,
    bpm:Number(s.bpm)||90,
    offset:Number(s.offset||0),
    beatGrid:s.beatGrid,
    backingGain:Number(s.backingGain??0.7),
    phrases:s.phrases.map(p=>({notes:p.notes.map(n=>({beat:n.beat,beats:n.beats,midi:n.midi}))}))
  })
  setAudio($('player'),new Blob([bytes],{type:'audio/wav'}))
  $('player').hidden=false;$('player').play()
  setStatus(`${s.title||'Untitled song'} (Tune preview)`,s.keyName?`${s.keyName} · ${s.chordsText||''}`:'Melody tone over backing')
}
$('detectMelody').onclick=()=>$('guideFile').click()
$('guideFile').onchange=async e=>{
  const file=e.target.files[0];e.target.value='';if(!file)return
  const s=song(), snapshot=JSON.stringify(s)
  const m4a=/\.m4a$/i.test(file.name)
  let bytes
  if(m4a){
    if(file.size>32*1024*1024)throw Error('Use an M4A guide up to 32 MB.')
    bytes=await file.arrayBuffer()
  }else{
    const audio=await decode(file)
    if(audio.duration>180)throw Error('Use a guide of at most three minutes.')
    bytes=wav(audio)
  }
  const result=await api.singMelody({bytes,m4a,bpm:s.bpm,offset:s.offset??0,beatGrid:s.beatGrid})
  if(song()!==s||JSON.stringify(s)!==snapshot)return problem('Song changed during analysis. Try again.')
  const cents=result.tuningCents
  const tuning=Math.abs(cents)>30 ? ` Guide tuning is about ${Math.abs(cents)} cents ${cents>0?'sharp':'flat'}.` : ''
  if(!confirm(`Detected ${result.phrases[0].notes.length} notes.${tuning} Replace the current melody?`))return
  s.phrases=result.phrases.map(p=>({id:uid(),voiceClipId:null,notes:p.notes.map(n=>({...n,id:uid()}))}))
  s.fittedLyrics=null
  s.lastNoteSources=null
  drawPhrases();save()
}
$('useSungVowels').onchange=e=>{song().useSungVowels=e.target.checked;updateMixOutdatedBadge();save()}
$('preferPhrases').onchange=e=>{song().preferPhrases=e.target.checked;updateMixOutdatedBadge();save()}
$('matchBacking').onclick=()=>fitPhraseTiming(null,true).catch(e=>problem(e.message))
$('fitTiming').onclick=()=>fitPhraseTiming(null)
for(const id of ['backingGain','vocalGain']){
  $(id).oninput=e=>{
    const v=Number(e.target.value);song()[id]=v
    e.target.style.setProperty('--pct',(v-e.target.min)/(e.target.max-e.target.min)*100+'%')
    $(id+'Val').textContent=v.toFixed(2)+'×'
    save()
  }
}
$('addPhrase').onclick=()=>{
  const s=song()
  const lastEnd=s.phrases.flatMap(p=>p.notes).reduce((m,n)=>Math.max(m,Number(n.beat)+Number(n.beats)),0)
  const added={id:uid(),voiceClipId:null,notes:[{id:uid(),beat:lastEnd+0.5,beats:1,midi:s.suggestedPitch??60,lyric:''}]}
  s.phrases.push(added)
  expandedPhrases.add(added.id)
  lyricsTargetPhrase=String(s.phrases.length-1)
  s.lastNoteSources=null
  drawPhrases();save()
}
$('importBacking').onclick=()=>$('backingFile').click()
$('backingFile').onchange=async e=>{
  const file=e.target.files[0];e.target.value=''
  if(!file)return
  if(file.size>80000000)return problem('Choose a backing track under 80 MB.')
  const ext=(file.name.split('.').pop()||'wav').toLowerCase()
  const bytes=new Uint8Array(await file.arrayBuffer())
  const stored=await api.singSaveBacking({bytes,ext})
  const s=song()
  delete s.instrumentals
  s.beatGrid=undefined;previousTempo.delete(s.id)
  s.backingFile=stored;s.backingName=file.name;s.backingStart=0;s.backingEnd=null
  await save();s.newBacking=stored;drawSinging()
}

function buildScorePayload(s){
  const sd=singingData()
  const voicesMap=Object.create(null)
  for(const sg of allSingers()){
    voicesMap[sg.id]=Object.create(null)
    for(const entry of sd.clips.filter(c=>c.singerId===sg.id)){
      if(!(entry.lyric in voicesMap[sg.id])||entry.lyric.startsWith('sustain-'))voicesMap[sg.id][entry.lyric]=entry.id
    }
  }
  // Keep legacy clip-ID lookup for any older songs that directly reference a clip ID.
  for(const clip of sd.clips){
    if(clip.id in voicesMap)continue
    const related=sd.clips.filter(c=>c.id===clip.id||c.singerId===clip.id||(clip.groupId&&c.groupId===clip.groupId))
    voicesMap[clip.id]=Object.create(null)
    for(const entry of related)if(!(entry.lyric in voicesMap[clip.id]))voicesMap[clip.id][entry.lyric]=entry.id
  }
  const phrases=s.phrases.map(p=>{
    const item={notes:p.notes.map(n=>({beat:Number(n.beat),beats:Number(n.beats),midi:Number(n.midi),lyric:String(n.lyric).trim()}))}
    if(p.voiceClipId)item.voice=p.voiceClipId
    return item
  })
  const score={bpm:Number(s.bpm),offset:Number(s.offset||0),beatGrid:s.beatGrid,defaultVoice:s.defaultClipId,voices:voicesMap,phrases,backingStart:Number(s.backingStart||0),backingGain:Number(s.backingGain??0.7),vocalGain:Number(s.vocalGain??1.0)}
  if(s.backingEnd!=null&&s.backingEnd>score.backingStart)score.backingEnd=Number(s.backingEnd)
  return score
}

$('importScoreJson').onclick=()=>{
  if($('songFileMenu'))$('songFileMenu').open=false
  const inp=document.createElement('input');inp.type='file';inp.accept='.json,application/json'
  inp.onchange=async()=>{
    const f=inp.files[0];if(!f)return
    try{
      const json=JSON.parse(await f.text())
      const s=song(),sd=singingData()
      s.beatGrid=validBeatGrid(json.beatGrid)?json.beatGrid:undefined
      if(typeof json.bpm==='number')s.bpm=Math.max(30,Math.min(300,json.bpm))
      if(typeof json.offset==='number')s.offset=Math.max(0,json.offset)
      if(typeof json.backingGain==='number')s.backingGain=Math.max(0,Math.min(1,json.backingGain))
      if(typeof json.vocalGain==='number')s.vocalGain=Math.max(0,Math.min(2,json.vocalGain))
      if(Array.isArray(json.phrases)){
        const singer=id=>id&&([...data.voices,...sd.clips].find(c=>c.id===id)||
          sd.clips.find(c=>c.name===id||c.lyric===id))
        const lead=singer(json.defaultVoice)
        if(lead)s.defaultClipId=lead.id
        const phrases=json.phrases.filter(p=>Array.isArray(p.notes)&&p.notes.length).map(p=>{
          const match=singer(p.voice)
          return {id:uid(),voiceClipId:match?.id||null,notes:p.notes.map(n=>({id:uid(),beat:Number(n.beat)||0,beats:Number(n.beats)||1,midi:Math.max(40,Math.min(81,Number(n.midi)||60)),lyric:String(n.lyric||'')}))}
        })
        if(phrases.length)s.phrases=phrases
      }
      await save();drawSinging()
    }catch(e){problem(e)}
  }
  inp.click()
}
$('exportScoreJson').onclick=()=>{
  if($('songFileMenu'))$('songFileMenu').open=false
  const s=song()
  if(!singingData().clips.length&&!data.voices.length)return problem('Choose a voice first.')
  const blob=new Blob([JSON.stringify(buildScorePayload(s),null,2)],{type:'application/json'})
  const a=document.createElement('a');a.href=URL.createObjectURL(blob)
  a.download=(s.title||'song').replace(/[/:]/g,'-')+'.score.json';a.click()
  setTimeout(()=>URL.revokeObjectURL(a.href),1000)
}

async function playSingStem(stem){
  const s=song();if(!s.lastFolder)return
  stopRollPlay()
  const bytes=await api.singAudio(s.lastFolder,stem)
  setAudio($('player'),new Blob([bytes],{type:'audio/wav'}))
  $('player').hidden=false;$('player').play()
  rollPlayMode='audio';if($('rollPlay'))$('rollPlay').innerHTML=icon('pause')
  startRollRAF()
  setStatus(`${s.title||'Untitled song'} (${stem==='vocal'?'Vocal':'Mix'})`,'Singing take')
}
$('playMix').onclick=()=>playSingStem('mix')
$('playVocal').onclick=()=>playSingStem('vocal')
$('renderMix').onclick=async()=>{
  if(singRendering)return
  const s=song()
  if(s.phrases.length===1&&s.lyrics?.trim()&&s.lyrics!==s.fittedLyrics&&s.phrases[0].notes.every(n=>!String(n.lyric||'').trim())&&!await fitLyrics(0))return
  if(singRendering||s!==song())return
  const err=validateScore(s)
  if(err)return problem(err)
  singRendering=true;singStopping=false;drawSinging()
  setStatus('Rendering singing mix…','Fitting syllables to melody and mixing with backing track')
  try{
    const ids=new Set([s.defaultClipId,...s.phrases.map(p=>p.voiceClipId)])
    const references=Object.fromEntries(data.voices.filter(v=>ids.has(v.id)).map(v=>[v.id,v.text]))
    const pLines=s.phrases.map(p=>String(p.lyrics||'').trim())
    const phraseText=pLines.length&&pLines.every(Boolean)?pLines.join('\n'):(s.lyrics===s.fittedLyrics?s.lyrics:null)
    const res=await api.singRender({title:s.title||'Song',backingFile:s.backingFile,score:{...buildScorePayload(s),useSungVowels:!!s.useSungVowels,phraseText,phraseVoices:s.preferPhrases?Object.keys(references):[]},references})
    if(res?.cancelled){setStatus('Render stopped','No incomplete audio was saved');return}
    s.lastFolder=res.folder;s.lastSeconds=res.seconds;s.lastNoteSources=res.noteSources||[]
    songMixFingerprints.set(s.id,songFingerprint(s))
    await save()
    await playSingStem('mix')
  }catch(e){problem(e);setStatus('Render interrupted','Check the message and try again')}
  finally{if(renderClip){renderClip=null;$('guidedDialog').close();$('guidedModeBar').hidden=false;$('guidedSaveNext').textContent='Save & Next'}singRendering=false;singStopping=false;drawSinging()}
}
$('stopSing').onclick=()=>{
  if(!singRendering||singStopping)return
  singStopping=true;drawSinging()
  api.singStop().catch(problem)
}
$('pickSeedvcDir').onclick=async()=>{
  const res=await api.pickPath({mode:'dir',title:'Choose your external Seed-VC folder containing inference.py'})
  if(!res?.path)return
  const svc=seedvcConfig()
  svc.dir=res.path
  if((!svc.python)&&res.autoPython)svc.python=res.autoPython
  await save();drawSinging()
}
$('pickSeedvcPy').onclick=async()=>{
  const res=await api.pickPath({mode:'file',title:'Choose the Python executable for your Seed-VC environment'})
  if(!res?.path)return
  seedvcConfig().python=res.path
  await save();drawSinging()
}
$('seedvcSteps').oninput=e=>{
  const v=Math.max(10,Math.min(50,Math.round(Number(e.target.value)||35)))
  seedvcConfig().steps=v;save()
}
$('seedvcShift').oninput=e=>{
  const v=Math.max(-12,Math.min(12,Math.round(Number(e.target.value)||0)))
  seedvcConfig().shift=v;save()
}
$('seedvcOffline').onchange=e=>{seedvcConfig().offline=!!e.target.checked;save()}
$('pickSeedvcGuide').onclick=async()=>{
  const res=await api.pickPath({
    mode:'file',
    title:'Choose an optional guide vocal audio file',
    filters:[{name:'Audio',extensions:['wav','mp3','m4a','aac','flac','aiff','ogg']}]
  })
  if(!res?.path)return
  song().seedvcGuidePath=res.path
  await save();drawSinging()
}
$('clearSeedvcGuide').onclick=async()=>{
  song().seedvcGuidePath=''
  await save();drawSinging()
}
$('refineSeedvc').onclick=async()=>{
  if(singRendering)return
  const s=song(),svc=seedvcConfig()
  if(!svc.dir||!svc.python)return problem('Choose your external Seed-VC folder and Python executable first.')
  if(!s.backingFile)return problem('Import a backing track first.')
  if(!s.seedvcGuidePath&&!s.lastFolder)return problem('Render a vocal stem or choose a guide vocal first.')
  singRendering=true;seedvcRefining=true;singStopping=false;drawSinging()
  setStatus('Refining vocal with Seed-VC…','Running external Seed-VC offline on this Mac')
  try{
    const res=await api.singRefineSeedVC({
      title:s.title||'Song',
      backingFile:s.backingFile,
      backingStart:Number(s.backingStart||0),
      backingEnd:s.backingEnd!=null&&s.backingEnd>(s.backingStart||0)?Number(s.backingEnd):null,
      backingGain:Number(s.backingGain??0.7),
      vocalGain:Number(s.vocalGain??1.0),
      targetVoiceId:s.defaultClipId,
      guidePath:s.seedvcGuidePath||'',
      lastFolder:s.lastFolder||'',
      seedvcDir:svc.dir,
      seedvcPython:svc.python,
      steps:Number(svc.steps??35),
      semiToneShift:Number(svc.shift??0),
      offline:svc.offline!==false
    })
    if(res?.cancelled){setStatus('Refinement stopped','No incomplete audio was saved');return}
    s.lastFolder=res.folder;s.lastSeconds=res.seconds
    songMixFingerprints.set(s.id,songFingerprint(s))
    await save()
    await playSingStem('mix')
  }catch(e){problem(e);setStatus('Refinement interrupted','Check the message and try again')}
  finally{singRendering=false;seedvcRefining=false;singStopping=false;drawSinging()}
}
$('exportMix').onclick=()=>$('singFormats').showModal()
document.querySelectorAll('[data-sing-export]').forEach(btn=>btn.onclick=async()=>{
  const [stem,ext]=btn.dataset.singExport.split(':')
  $('singFormats').close()
  const s=song();if(!s.lastFolder)return
  await api.singExport(s.lastFolder,stem,ext)
})

// Singing clip record / import / trim modal
let clipBuf=null
let clipRegions=[], activeClipRegion=null, clipRegionGroup=null
function drawClipRegions(){
  const host=$('clipRegionList');host.replaceChildren()
  clipRegions.forEach((region,i)=>{
    const row=document.createElement('div');row.className='row'
    const select=document.createElement('button');select.type='button';select.className='small'
    select.textContent=`${i+1}. ${region.start.toFixed(2)}–${region.end.toFixed(2)} s`
    select.onclick=()=>{
      activeClipRegion=region
      clipTrimmer.setRange(region.start,region.end)
      $('clipLyric').value=region.lyric
      drawClipRegions()
    }
    const input=document.createElement('input');input.placeholder='Enter syllable';input.value=region.lyric
    input.setAttribute('aria-label',`Syllable for region ${i+1}`)
    input.oninput=()=>{region.lyric=input.value}
    const remove=document.createElement('button');remove.type='button';remove.className='small';remove.textContent='Remove'
    remove.onclick=()=>{clipRegions.splice(i,1);if(activeClipRegion===region)activeClipRegion=null;drawClipRegions()}
    row.append(select,input,remove);host.append(row)
  })
  $('updateClipRegion').hidden=!activeClipRegion
  $('saveClipRegions').hidden=!clipRegions.length||!!editingClip
  $('suggestClipRegions').hidden=!!editingClip
  $('alignClipTranscript').hidden=!!editingClip
  $('addClipRegion').hidden=!!editingClip
  $('saveClip').hidden=!!clipRegions.length&&!editingClip
}
$('applyClipTimes').onclick=()=>{
  const start=Number($('clipStartTime').value),end=Number($('clipEndTime').value)
  if(!clipDecoded||!Number.isFinite(start)||!Number.isFinite(end)||start<0||end>clipDecoded.duration||end-start<.15||end-start>10)
    return problem('Choose valid times within the recording, 0.15–10 seconds apart.')
  clipTrimmer.setRange(start,end)
}
$('addClipRegion').onclick=()=>{
  if(!clipDecoded||!clipBuf)return problem('Select an audible region first.')
  clipRegions.push({start:clipTrimStart,end:clipTrimEnd,lyric:$('clipLyric').value.trim()})
  activeClipRegion=null;drawClipRegions()
}
$('updateClipRegion').onclick=()=>{
  if(!activeClipRegion||!clipBuf)return
  Object.assign(activeClipRegion,{start:clipTrimStart,end:clipTrimEnd,lyric:$('clipLyric').value.trim()})
  drawClipRegions()
}
$('suggestClipRegions').onclick=async()=>{
  const audio=clipDecoded;if(!audio)return problem('Import or record audio first.')
  if(audio.duration>180)return problem('Use a recording of at most three minutes.')
  const button=$('suggestClipRegions');button.disabled=true
  try{
    const result=await api.singRegions(wav(audio))
    if(clipDecoded!==audio)return
    for(const r of result.regions){
      if(r.end-r.start>=.15)clipRegions.push({start:r.start,end:Math.min(r.end,r.start+10),lyric:''})
    }
    activeClipRegion=null;drawClipRegions()
  }finally{button.disabled=false}
}
$('alignClipTranscript').onclick=async()=>{
  const audio=clipDecoded;if(!audio)return problem('Import or record audio first.')
  if(audio.duration>180)return problem('Use a recording of at most three minutes.')
  const text=$('clipTranscript').value.trim()
  if(!text)return problem('Enter or suggest a transcript first.')
  const button=$('alignClipTranscript');button.disabled=true
  try{
    const result=await api.singAlignRegions({bytes:wav(audio),text})
    if(clipDecoded!==audio)return
    for(const r of result.regions||[]){
      if(r.end-r.start>=.05)clipRegions.push({start:r.start,end:Math.min(r.end,r.start+10),lyric:r.lyric||''})
    }
    activeClipRegion=null;drawClipRegions()
  }finally{button.disabled=false}
}
function updateClipNewSingerUI(){
  $('clipNewSingerWrap').hidden=$('clipSinger').value!==NEW_SINGER_VALUE
}
function applyClipModeUI(){
  const isLong=!editingClip&&clipCaptureMode==='long'
  $('clipModeBar').hidden=!!editingClip
  document.querySelectorAll('[data-clip-mode]').forEach(b=>b.setAttribute('aria-selected',String(b.dataset.clipMode===clipCaptureMode)))
  $('clipNameWrap').hidden=isLong
  $('clipLyricWrap').hidden=isLong
  $('clipModalTitle').textContent=editingClip?'Edit & trim syllable clip':(isLong?'Record a singer sample':'Record a syllable clip')
  $('clipModalDesc').textContent=isLong?'Read 10–15 seconds naturally. This creates or upgrades the singer’s main voice reference.':'Select a part of the original recording, give it a syllable, and add it to the list. Listen and adjust every selection.'
  $('clipTranscriptLabel').textContent=isLong?'Text to read / exact words spoken':'Original recording transcript (edit and review)'
  $('clipPromptSelect').hidden=!isLong
  $('suggestClipTranscript').hidden=isLong
  $('clipTranscript').classList.toggle('long-prompt',isLong)
  $('saveClip').textContent=isLong?'Save singer sample':(editingClip?'Save changes':'Save clip')
  $('suggestClipRegions').hidden=!!editingClip||isLong
  $('alignClipTranscript').hidden=!!editingClip||isLong
  $('addClipRegion').hidden=!!editingClip||isLong
  if(isLong){
    if(!$('clipTranscript').value.trim())$('clipTranscript').value=READING_PROMPTS[Number($('clipPromptSelect').value)||0]
    fillSingerSelect($('clipSinger'),$('clipSinger').value||song().defaultClipId,{allowUnassigned:false,allowNew:true})
  }else{
    fillSingerSelect($('clipSinger'),$('clipSinger').value||song().defaultClipId,{allowUnassigned:true,allowNew:true})
  }
  updateClipNewSingerUI()
  if(clipDecoded)reviewClipAudio(clipDecoded)
}
document.querySelectorAll('[data-clip-mode]').forEach(btn=>btn.onclick=()=>{
  if(clipRecorder?.state==='recording')return
  clipCaptureMode=btn.dataset.clipMode
  applyClipModeUI()
})
$('clipSinger').onchange=updateClipNewSingerUI
$('clipPromptSelect').onchange=e=>{$('clipTranscript').value=READING_PROMPTS[Number(e.target.value)||0]}

$('saveClipRegions').onclick=async()=>{
  const audio=clipDecoded;if(!audio||!clipRegions.length)return
  if(clipRegions.some(r=>!r.lyric.trim()||r.end-r.start<.15||r.end-r.start>10))return problem('Give every region a syllable and keep each selection between 0.15 and 10 seconds.')
  let targetSingerId=$('clipSinger').value||null
  if(targetSingerId===NEW_SINGER_VALUE){
    const created=addCustomSinger($('clipNewSingerName').value)
    targetSingerId=created.id
    fillSingerSelect($('clipSinger'),created.id,{allowUnassigned:true,allowNew:true})
    $('clipNewSingerName').value='';updateClipNewSingerUI()
  }
  const button=$('saveClipRegions');button.disabled=true
  clipRegionGroup ||= uid()
  try{
    while(clipRegions.length){
      const region=clipRegions[0],lyric=region.lyric.trim()
      if(!region.savedId){
        const id=await api.singSaveClip(wav(sliceAudioView(audio,region.start,region.end)))
        region.savedId=id
        singingData().clips.push({id,name:($('clipName').value.trim()||'Clip')+' · '+lyric,lyric,groupId:clipRegionGroup,singerId:targetSingerId,transcript:$('clipTranscript').value})
      }
      await saveClipsChecked()
      clipRegions.shift();activeClipRegion=null;drawClipRegions()
    }
    $('clipDialog').close();drawSinging()
  }finally{button.disabled=false}
}
function reviewClipAudio(audio){
  const isLong=!editingClip&&clipCaptureMode==='long'
  const minLen=isLong?3.0:0.15,maxLen=isLong?30.0:10.0
  clipTrimStart=0;clipTrimEnd=Math.min(audio.duration,maxLen)
  const validate=(s,e)=>{
    clipTrimStart=s;clipTrimEnd=e
    $('clipStartTime').value=s.toFixed(2);$('clipEndTime').value=e.toFixed(2)
    const kept=e-s
    if(kept<minLen||kept>maxLen+0.4){
      $('clipWarning').textContent=isLong
        ?(kept<minLen?'Keep at least 3 seconds — ideally 10 to 15.':'Trim this sample down to 30 seconds or less (10–15 s is ideal).')
        :(kept<minLen?'Keep at least 0.15 seconds with a clear vowel.':'Trim this syllable clip down to 10 seconds or less (0.3–1.2 s is ideal).')
      $('saveClip').disabled=true;clipBuf=null;return
    }
    try{
      clipBuf=wav(sliceAudioView(audio,s,e))
      $('clipWarning').textContent=''
      $('saveClip').disabled=false
    }catch(err){
      $('clipWarning').textContent=err.message;$('saveClip').disabled=true;clipBuf=null
    }
  }
  clipTrimmer=createTrimmer($('clipTrimmerHost'),{
    audio,start:clipTrimStart,end:clipTrimEnd,minLength:minLen,maxLength:maxLen,label:isLong?'singer sample':'syllable clip',onChange:validate
  })
  validate(clipTrimStart,clipTrimEnd)
  if(!isLong&&audio.duration<=160)showAnalysis($('clipTrimmerHost'),{kind:'clip',bytes:wav(audio)},clipTrimmer)
}
async function reviewClip(blob){
  const audio=await decode(blob)
  clipDecoded=audio
  reviewClipAudio(audio)
}
$('suggestClipTranscript').onclick=async()=>{
  const audio=clipDecoded
  if(!audio)return problem('Import or record audio first.')
  if(audio.duration>180)return problem('Use a recording of at most three minutes.')
  const before=$('clipTranscript').value
  const button=$('suggestClipTranscript');button.disabled=true
  try{
    const result=await api.singTranscript(wav(audio))
    if(clipDecoded===audio&&$('clipTranscript').value===before)$('clipTranscript').value=result.text
  }finally{button.disabled=false}
}
function openClipModal(mode,clip=null,startInLong=false){
  ref.pause();$('player').pause();stopTrimAudio()
  editingClip=mode==='edit'?clip:null
  clipCaptureMode=(!editingClip&&startInLong)?'long':'syllables'
  clipBuf=null;clipDecoded=null;clipRegions=[];activeClipRegion=null;clipRegionGroup=null;drawClipRegions()
  $('clipName').value=editingClip?editingClip.name:''
  $('clipLyric').value=editingClip?editingClip.lyric:''
  $('clipNewSingerName').value=''
  $('clipPromptSelect').value='0'
  $('clipTranscript').value=editingClip?.transcript||''
  fillSingerSelect($('clipSinger'),editingClip?editingClip.singerId:(song().defaultClipId||allSingers()[0]?.id||NEW_SINGER_VALUE),{allowUnassigned:clipCaptureMode!=='long',allowNew:true})
  $('captureClip').hidden=mode!=='record'
  $('deleteClipBtn').hidden=!editingClip
  $('clipWarning').textContent=''
  $('clipTrimmerHost').hidden=true;$('clipTrimmerHost').replaceChildren()
  $('saveClip').disabled=!editingClip
  applyClipModeUI()
  $('clipDialog').showModal()
  if(editingClip){
    api.singClip(editingClip.id).then(b=>reviewClip(new Blob([b],{type:'audio/wav'}))).catch(problem)
  }
}
$('recordClip').onclick=()=>openClipModal('record')
$('importClip').onclick=()=>$('clipFile').click()
$('clipFile').onchange=async e=>{
  const f=e.target.files[0];e.target.value=''
  if(!f)return
  if(f.size>25000000)return problem('Choose a clip under 25 MB.')
  openClipModal('import')
  $('clipName').value=f.name.replace(/\.[^.]+$/,'')
  $('clipLyric').value=$('clipName').value.split(/[^A-Za-zА-Яа-яЁё0-9]+/).find(Boolean)||''
  await reviewClip(f)
}
function releaseClipRec(){
  cancelAnimationFrame(clipFrame);clipStream?.getTracks().forEach(t=>t.stop());clipStream=null
  clipContext?.close();clipContext=null
  $('clipMeter').hidden=true;$('captureClip').disabled=false
  $('captureClip').innerHTML='<span class="dot"></span>Start recording'
}
$('captureClip').onclick=async()=>{
  if(clipRecorder?.state==='recording'){clipRecorder.stop();return}
  $('captureClip').disabled=true;$('clipWarning').textContent=''
  try{
    if(!await api.permission())throw Error('Allow microphone access in System Settings → Privacy & Security, then restart Studio.')
    if(!$('clipDialog').open)return
    clipStream=await navigator.mediaDevices.getUserMedia({audio:{echoCancellation:false,noiseSuppression:false,autoGainControl:false,channelCount:1}})
    if(!$('clipDialog').open){releaseClipRec();return}
    stopTrimAudio();$('clipTrimmerHost').hidden=true;$('saveClip').disabled=true;clipBuf=null
    clipContext=new AudioContext()
    const analyser=clipContext.createAnalyser(),samples=new Float32Array(2048)
    clipContext.createMediaStreamSource(clipStream).connect(analyser)
    const chunks=[],rec=new MediaRecorder(clipStream)
    clipRecorder=rec
    rec.ondataavailable=e=>chunks.push(e.data)
    rec.onstop=async()=>{
      if(rec!==clipRecorder)return
      releaseClipRec();clipRecorder=null
      if($('clipDialog').open)await reviewClip(new Blob(chunks,{type:rec.mimeType}))
    }
    rec.onerror=e=>{releaseClipRec();problem(e.error)}
    rec.start()
    $('captureClip').disabled=false;$('clipMeter').hidden=false
    const start=performance.now()
    const maxSec=(!editingClip&&clipCaptureMode==='long')?30.0:10.0
    const limit=setTimeout(()=>{if(rec.state==='recording')rec.stop()},maxSec*1000)
    rec.addEventListener('stop',()=>clearTimeout(limit))
    const tick=()=>{
      if(rec.state!=='recording')return
      const t=(performance.now()-start)/1000
      $('captureClip').textContent='■  Stop  ·  '+t.toFixed(1)+' s'
      analyser.getFloatTimeDomainData(samples);wave($('clipMeter'),samples)
      if(t>=maxSec)rec.stop()
      else clipFrame=requestAnimationFrame(tick)
    }
    tick()
  }catch(e){releaseClipRec();problem(e)}
}
$('clipDialog').onclose=()=>{
  if(clipRecorder?.state==='recording')clipRecorder.stop()
  clipRecorder=null;releaseClipRec();stopTrimAudio();clipBuf=null;clipDecoded=null
}
$('deleteClipBtn').onclick=async()=>{
  if(editingClip&&await trashClips([editingClip.id]))$('clipDialog').close()
}
$('clipForm').onsubmit=async e=>{
  e.preventDefault()
  const isLong=!editingClip&&clipCaptureMode==='long'
  if(isLong){
    if(!clipBuf)return problem('Record a longer sample first.')
    $('saveClip').disabled=true
    try{
      const sel=$('clipSinger').value
      const isNew=sel===NEW_SINGER_VALUE
      await saveLongerSingerSample({
        targetSingerId:isNew?null:sel,
        newName:isNew?$('clipNewSingerName').value:null,
        text:$('clipTranscript').value,
        wavBuf:clipBuf
      })
      $('clipDialog').close();draw();drawSinging()
    }finally{$('saveClip').disabled=false}
    return
  }
  const name=$('clipName').value.trim(),lyric=$('clipLyric').value.trim()
  if(!name||!lyric||(!editingClip&&!clipBuf))return problem('Provide a clip name, lyric syllable, and audio.')
  $('saveClip').disabled=true
  try{
    let targetSingerId=$('clipSinger').value||null
    if(targetSingerId===NEW_SINGER_VALUE){
      const created=addCustomSinger($('clipNewSingerName').value)
      targetSingerId=created.id
    }
    const sd=singingData()
    if(editingClip){
      const trimmed=clipDecoded&&(clipTrimStart>0.01||clipTrimEnd<clipDecoded.duration-0.01)
      if(trimmed&&clipBuf)await api.singReplaceClip(editingClip.id,clipBuf)
      Object.assign(editingClip,{name,lyric,singerId:targetSingerId,transcript:$('clipTranscript').value})
    }else{
      const id=await api.singSaveClip(clipBuf)
      sd.clips.push({id,name,lyric,singerId:targetSingerId,transcript:$('clipTranscript').value})
    }
    await save();$('clipDialog').close();drawSinging()
  }finally{$('saveClip').disabled=false}
}

document.querySelectorAll('.close').forEach(el=>el.onclick=()=>el.closest('dialog').close())
$('folder').onclick=()=>activeWorkspace==='singing'?api.singReveal():api.reveal()
$('scope').onclick=()=>$('ranges').hidden=!$('ranges').hidden
document.addEventListener('click',e=>{
  if(e.target!==$('scope'))$('ranges').hidden=true
  const menu=$('songFileMenu')
  if(menu?.open&&!menu.contains(e.target))menu.open=false
})
document.addEventListener('keydown',e=>{
  if(e.key==='Escape'&&activeWorkspace==='singing'&&selectingClips&&!changingClips&&!document.querySelector('dialog[open]')){
    setClipSelectionMode(false)
    $('selectClips').focus()
    return
  }
  if(e.key==='Escape'&&$('songFileMenu')?.open){
    $('songFileMenu').open=false
    $('songFileMenu').querySelector('summary')?.focus()
  }
})
if($('timingTools')){
  $('timingTools').open=localStorage.getItem('edkest.timingTools')==='1'
  $('timingTools').ontoggle=()=>localStorage.setItem('edkest.timingTools',$('timingTools').open?'1':'0')
}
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
async function generate(mode,passage){
  if(busy)return
  if(!sample())return modal('record')
  const p=project(),el=$('script')
  let lines=mode==='book'?texts():[el.value]
  const rules=mode==='book'?lines.map((_,i)=>assignments()[i]||[]):[assignments()[p.index]||[]]
  let preview
  if(mode==='preview'){
    const selected=el.value.slice(el.selectionStart,el.selectionEnd).trim()
    const first=el.value.trim().split(/\n\s*\n/).find(part=>part.replace(/\[\[pause:(?:0\.25|0\.5|1)\]\]/g,'').trim())||''
    const text=selected||first.slice(0,280).replace(/\s+\S*$/g,m=>first.length>280?'':m)
    if(text.length>900)return problem('Choose a shorter preview of up to 900 characters.')
    if(rules[0].length)preview={text,prefix:selected?el.value.slice(0,el.selectionStart)+el.value.slice(el.selectionStart,el.selectionEnd).match(/^\s*/)[0]:el.value.slice(0,el.value.indexOf(first))}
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
  if(passage)Object.assign(spec,passage)
  $('player').pause();ref.pause();stopTrimAudio()
  if(!passage)current=null
  running(true)
  $('progress').removeAttribute('value')
  setStatus('Preparing the local voice…',p.title+' · '+p.lang.toUpperCase()+' · '+mode)
  try{
    const folder=await api.start(spec)
    if(passage){
      setStatus(folder?'Passage exported':'Export cancelled',p.title)
      return
    }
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
    b.append(sub);b.onclick=()=>{$('history').close();selectWorkspace('narration');return loadTake(t)}
    $('list').append(b)
  }
  $('history').showModal()
}
// Guided syllable recording dialog (solfege, English/Russian packs, vowels, profile, missing syllables, karaoke & phone import)
const SOLFEGE_PACK=[
  {lyric:'do',midi:60,hint:'Hold a clear open “oh” on C4'},
  {lyric:'re',midi:62,hint:'Soft “r” into steady “eh” on D4'},
  {lyric:'mi',midi:64,hint:'Gentle “m” into bright “ee” on E4'},
  {lyric:'fa',midi:65,hint:'Light “f” into open “ah” on F4'},
  {lyric:'so',midi:67,hint:'Clean “s” into round “oh” on G4'},
  {lyric:'la',midi:69,hint:'Easy “l” into steady “ah” on A4'},
  {lyric:'ti',midi:71,hint:'Crisp “t” into bright “ee” on B4'},
]
const ESSENTIALS_WORDS='the a I you me my we be so no go oh yeah love to and in it is on of up all your for that this can will now down one way day night time heart know see just like don\'t light new here there ev ry ing er ly na la da ba ma ha wa ya'.split(/\s+/)
const RUSSIAN_WORDS=[...new Set('я ты мы он не на но да до по то те ты ме ня бе ве ла ли лю ра ре ро ка ко ни ой ай ей ё ю'.split(/\s+/))]
const VOWELS_PACK=[
  {lyric:'ah',midi:null,hint:'Open, relaxed “ah” (as in father)'},
  {lyric:'eh',midi:null,hint:'Clear “eh” (as in bed)'},
  {lyric:'ee',midi:null,hint:'Bright steady “ee” (as in see)'},
  {lyric:'oh',midi:null,hint:'Round “oh” (as in go)'},
  {lyric:'oo',midi:null,hint:'Smooth “oo” (as in moon)'},
  {lyric:'la',midi:null,hint:'Light “l” into open “ah”'},
  {lyric:'na',midi:null,hint:'Soft “n” into open “ah”'},
  {lyric:'mm',midi:null,hint:'Steady nasal hum “mm”'},
]
let gItems=[],gIdx=0,gDone=new Set(),gSkipped=new Set(),gGroup=null,createdGuidedSingerId=null
let gStream=null,gRec=null,gCtx=null,gFrame=null,gCleaning=false,gCleanedBytes=null,gAudio=new Audio()
let karaokeRunning=false,karaokeToken=0,karaokePhase='idle',karaokeToneCtx=null,karaokeMicStream=null,karaokeMicCtx=null,karaokeMicNode=null
let phoneImporting=false,phoneImportToken=0

if($('karaokeHeadphones')){
  $('karaokeHeadphones').checked=localStorage.getItem('edkest.karaokeHeadphones')==='1'
  $('karaokeHeadphones').onchange=()=>localStorage.setItem('edkest.karaokeHeadphones',$('karaokeHeadphones').checked?'1':'0')
}

function buildGuidedPack(kind){
  if(kind==='profile'){
    if(!data.voices.some(v=>v.id===$('guidedSinger').value&&v.text?.trim()))return []
    return VOWELS_PACK.slice(0,5).map(x=>({...x}))
  }
  if(kind==='solfege')return SOLFEGE_PACK.map(x=>({...x}))
  if(kind==='essentials')return ESSENTIALS_WORDS.map(w=>({lyric:w,midi:60,hint:`Say “${w}” as it sounds in a song, on one comfortable note`}))
  if(kind==='russian')return RUSSIAN_WORDS.map(w=>({lyric:w,midi:60,hint:`Пропойте «${w}» на одной удобной ноте`}))
  if(kind==='vowels')return VOWELS_PACK.map(x=>({...x}))
  const selSinger=$('guidedSinger').value||null
  const existing=new Set(singingData().clips.filter(c=>(c.singerId||null)===selSinger).map(c=>String(c.lyric||'').trim().toLowerCase()))
  const s=song()
  const own=s.phrases.filter(p=>(p.voiceClipId||s.defaultClipId||null)===selSinger)
  const sourcePhrases=own.length?own:s.phrases
  const seen=new Set(),out=[]
  for(const n of sourcePhrases.flatMap(p=>p.notes||[])){
    const clean=String(n.lyric||'').trim()
    if(!clean)continue
    const key=clean.toLowerCase()
    if(existing.has(key)||seen.has(key))continue
    seen.add(key)
    out.push({lyric:clean,midi:n.midi,hint:`Suggested pitch ${midiName(n.midi)} from your song`})
  }
  return out
}
function stopKaraokeTone(){
  if(karaokeToneCtx){karaokeToneCtx.close().catch(()=>{});karaokeToneCtx=null}
}
function playKaraokeTone(midi,duration=0.55){
  stopKaraokeTone()
  const ctx=new AudioContext()
  karaokeToneCtx=ctx
  const freq=440*Math.pow(2,(Math.max(36,Math.min(93,midi))-69)/12)
  const osc1=ctx.createOscillator(),osc2=ctx.createOscillator(),g1=ctx.createGain(),g2=ctx.createGain(),master=ctx.createGain()
  osc1.frequency.value=freq;osc2.frequency.value=freq*2
  g1.gain.value=0.25;g2.gain.value=0.055
  const now=ctx.currentTime
  master.gain.setValueAtTime(0,now)
  master.gain.linearRampToValueAtTime(1,now+0.025)
  master.gain.setValueAtTime(1,now+Math.max(0.05,duration-0.05))
  master.gain.linearRampToValueAtTime(0,now+duration)
  osc1.connect(g1).connect(master);osc2.connect(g2).connect(master);master.connect(ctx.destination)
  osc1.start(now);osc2.start(now);osc1.stop(now+duration+0.02);osc2.stop(now+duration+0.02)
  setTimeout(()=>{if(karaokeToneCtx===ctx){ctx.close().catch(()=>{});karaokeToneCtx=null}},Math.round((duration+0.15)*1000))
}
function playReferenceTone(midi){playKaraokeTone(midi,0.55)}
function releaseKaraokeMic(){
  if(karaokeMicNode){try{karaokeMicNode.disconnect()}catch{}karaokeMicNode.onaudioprocess=null;karaokeMicNode=null}
  if(karaokeMicStream){karaokeMicStream.getTracks().forEach(t=>t.stop());karaokeMicStream=null}
  if(karaokeMicCtx){karaokeMicCtx.close().catch(()=>{});karaokeMicCtx=null}
}
function stopKaraoke(){
  karaokeToken++
  karaokeRunning=false
  karaokePhase='idle'
  stopKaraokeTone()
  releaseKaraokeMic()
  if($('karaokeDot'))$('karaokeDot').hidden=true
  if($('karaokeHold'))$('karaokeHold').style.setProperty('--p','0%')
}
function clearGuidedPreview(){
  gAudio.pause();gCleanedBytes=null
  $('guidedStatusRow').hidden=true;$('guidedPlayCleaned').hidden=true;$('guidedSaveNext').hidden=true
  $('guidedStatus').textContent=''
}
function updateGuidedNewSingerUI(){
  $('guidedNewSingerWrap').hidden=$('guidedSinger').value!==NEW_SINGER_VALUE
}
function setKaraokeCardState(statusText,fail=false){
  if($('karaokeStatus')){
    $('karaokeStatus').textContent=statusText
    $('karaokeStatus').classList.toggle('fail',!!fail)
  }
}
function applyGuidedModeUI(){
  const isLong=guidedCaptureMode==='long'
  const isKaraoke=!renderClip&&guidedCaptureMode==='karaoke'
  document.querySelectorAll('[data-guided-mode]').forEach(b=>{
    b.setAttribute('aria-selected',String(b.dataset.guidedMode===guidedCaptureMode))
    b.disabled=gRec?.state==='recording'||gCleaning||karaokeRunning||phoneImporting
  })
  $('guidedTitle').textContent=isLong?'Record a singer sample':'Record a voice'
  $('guidedPackWrap').hidden=isLong||!!renderClip
  $('guidedNameWrap').hidden=isLong||isKaraoke||!!renderClip
  $('guidedLongSection').hidden=!isLong
  $('guidedSyllablesSection').hidden=isLong
  $('karaokeSection').hidden=!isKaraoke
  $('guidedBody').hidden=isLong||isKaraoke
  $('guidedAutoWrap').hidden=isLong||isKaraoke||!!renderClip
  $('guidedCapture').hidden=isKaraoke
  $('guidedSkip').hidden=isLong||isKaraoke||!!renderClip
  $('karaokeStartBtn').hidden=!isKaraoke
  $('importPhoneBtn').hidden=!isKaraoke
  $('guidedSaveLong').hidden=!isLong
  $('guidedSaveLongContinue').hidden=!isLong
  if(isLong){
    $('guidedIntro').textContent='Read 10–15 seconds naturally. Save to create or upgrade the singer, then continue to syllables.'
    if(!$('guidedReadingText').value.trim())$('guidedReadingText').value=READING_PROMPTS[Number($('guidedPromptSelect').value)||0]
    $('guidedSaveNext').hidden=true;$('guidedStatusRow').hidden=true
    $('guidedSaveLong').disabled=!guidedLongBuf
    $('guidedSaveLongContinue').disabled=!guidedLongBuf
    $('guidedCapture').disabled=false
    $('guidedCapture').innerHTML=gRec?.state==='recording'?'■ Stop':(guidedLongBuf?'<span class="dot"></span>Record again':'<span class="dot"></span>Start recording')
    fillSingerSelect($('guidedSinger'),$('guidedSinger').value||song().defaultClipId,{allowUnassigned:false,allowNew:true})
  }else{
    if(!renderClip)fillSingerSelect($('guidedSinger'),$('guidedSinger').value,{allowUnassigned:true,allowNew:true})
    renderGuided()
  }
  updateGuidedNewSingerUI()
}
document.querySelectorAll('[data-guided-mode]').forEach(btn=>btn.onclick=()=>{
  if(gRec?.state==='recording'||gCleaning||karaokeRunning||phoneImporting)return
  stopKaraoke()
  clearGuidedPreview()
  $('guidedError').hidden=true
  guidedCaptureMode=btn.dataset.guidedMode
  applyGuidedModeUI()
})
$('guidedPromptSelect').onchange=e=>{$('guidedReadingText').value=READING_PROMPTS[Number(e.target.value)||0]}
$('guidedSwitchLongBtn').onclick=()=>{guidedCaptureMode='long';applyGuidedModeUI()}

let renderClip=null
api.onSingNeedClip(request=>{
  if(!singRendering||singStopping)return
  if($('guidedDialog').open){api.singStop().catch(problem);return}
  renderClip=request
  stopClipPlayback();stopTrimAudio();stopKaraoke();ref.pause();$('player').pause()
  guidedCaptureMode='syllables'
  clearGuidedPreview()
  gItems=[request];gIdx=0;gDone=new Set();gSkipped=new Set();gGroup=uid();createdGuidedSingerId=null
  $('guidedError').hidden=true
  fillSingerSelect($('guidedSinger'),request.voice,{allowUnassigned:false,allowNew:false})
  applyGuidedModeUI()
  const singer=$('guidedSinger')
  if(singer.value!==request.voice){
    const legacy=singingData().clips.find(c=>c.id===request.voice)
    singer.replaceChildren(new Option(legacy?.name||'Assigned singer',request.voice))
  }
  $('guidedTitle').textContent='Render paused'
  for(const key of ['guidedModeBar','guidedPackWrap','guidedNameWrap','guidedAutoWrap','guidedSkip'])$(key).hidden=true
  $('guidedSaveNext').textContent='Save & resume'
  $('guidedDialog').showModal()
})
function renderGuided(){
  const profile=$('guidedPack').value==='profile'
  const isKaraoke=!renderClip&&guidedCaptureMode==='karaoke'
  const locked=gCleaning||gRec?.state==='recording'||karaokeRunning||phoneImporting
  $('guidedPack').disabled=locked
  $('guidedSinger').disabled=!!renderClip||locked||!!gCleanedBytes
  $('karaokeOctave').disabled=karaokeRunning||phoneImporting
  $('karaokePass').disabled=karaokeRunning||phoneImporting
  $('karaokeHeadphones').disabled=karaokeRunning||phoneImporting
  $('importPhoneBtn').disabled=karaokeRunning||phoneImporting
  $('guidedIntro').textContent=isKaraoke
    ?'Hands-free: hear the note, sing it, and each close-enough take is saved as a clip.'
    :(profile?'Select a Narration voice with a transcribed reading. Sing each vowel for 1–2 seconds on a comfortable steady pitch.':'Say each syllable steadily. Silence and low rumble are trimmed automatically.')
  const pills=$('guidedProgress')
  pills.replaceChildren(...gItems.map((item,i)=>{
    const b=document.createElement('button');b.type='button'
    b.className='guided-pill'+(i===gIdx?' current':(gDone.has(i)?' done':''))
    b.textContent=(gDone.has(i)?'✓ ':'')+item.lyric
    b.onclick=()=>{if(locked)return;gIdx=i;clearGuidedPreview();renderGuided()}
    return b
  }))
  const cur=gItems[gIdx]
  if(isKaraoke){
    const allDone=gItems.length>0&&gDone.size>=gItems.length
    $('karaokeSection').hidden=false
    $('guidedBody').hidden=gItems.length>0&&!allDone
    if(!gItems.length){
      $('karaokeCard').hidden=true
      $('guidedBody').hidden=false
      $('guidedStep').textContent='No items'
      $('guidedTarget').textContent='—'
      $('guidedHint').textContent=$('guidedPack').value==='songMissing'?'Your song has no missing syllable clips.':'Choose a singer with a transcribed Narration reading first.'
      $('guidedToneBtn').hidden=true
      $('guidedSwitchLongBtn').hidden=$('guidedPack').value!=='profile'
      $('karaokeStartBtn').hidden=true
      $('guidedClose').textContent='Close'
      return
    }
    if(allDone||!cur){
      $('karaokeCard').hidden=true
      $('guidedBody').hidden=false
      $('guidedStep').textContent='Complete'
      $('guidedTarget').textContent='Done'
      $('guidedHint').textContent=profile?'Enable Use sung vowels in the song to blend matching sustained vowels.':`Saved ${gDone.size} syllable clip${gDone.size===1?'':'s'} as one singer group.`
      $('guidedToneBtn').hidden=true;$('guidedSwitchLongBtn').hidden=true
      $('karaokeStartBtn').hidden=true
      $('guidedClose').textContent='Done'
      return
    }
    $('karaokeCard').hidden=false
    $('guidedBody').hidden=true
    $('karaokeStartBtn').hidden=false
    $('karaokeStartBtn').disabled=phoneImporting
    $('karaokeStartBtn').textContent=karaokeRunning?'Stop':(gDone.size?'Continue':'Start karaoke')
    $('karaokeStep').textContent=`${gIdx+1} of ${gItems.length}`
    $('karaokeHold').textContent=holdText(cur.lyric)
    if(!karaokeRunning)$('karaokeHold').style.setProperty('--p','0%')
    $('karaokeHint').textContent=cur.hint
    const shift=Number($('karaokeOctave').value)||0
    const targetMidi=cur.midi==null?null:cur.midi+shift
    $('karaokeNote').hidden=targetMidi==null
    $('karaokeMeter').hidden=targetMidi==null
    if(targetMidi!=null)$('karaokeNote').textContent=`Note ${midiName(targetMidi)}`
    if(!karaokeRunning)setKaraokeCardState('Press Start karaoke and sing each one when the bar moves.',false)
    $('guidedClose').textContent='Close'
    return
  }
  $('karaokeSection').hidden=true
  $('guidedBody').hidden=false
  if(!gItems.length){
    $('guidedStep').textContent='No items'
    $('guidedTarget').textContent='—'
    $('guidedHint').textContent=$('guidedPack').value==='songMissing'?'Your song has no missing syllable clips.':'Choose a singer with a transcribed Narration reading first.'
    $('guidedToneBtn').hidden=true;$('guidedCapture').disabled=true;$('guidedSkip').disabled=true
    $('guidedSwitchLongBtn').hidden=$('guidedPack').value!=='profile'
    return
  }
  $('guidedSwitchLongBtn').hidden=true
  if(!cur){
    $('guidedStep').textContent='Complete'
    $('guidedTarget').textContent='Done'
    $('guidedHint').textContent=profile?'Enable Use sung vowels in the song to blend matching sustained vowels.':`Saved ${gDone.size} syllable clip${gDone.size===1?'':'s'} as one singer group.`
    $('guidedToneBtn').hidden=true;$('guidedCapture').disabled=true;$('guidedSkip').disabled=true
    $('guidedClose').textContent='Done'
    return
  }
  $('guidedClose').textContent='Close'
  $('guidedStep').textContent=`${gIdx+1} of ${gItems.length}`
  if(renderClip){
    $('guidedIntro').textContent='Record the missing sound for this singer. Your completed notes are kept while the render is paused.'
    $('guidedStep').textContent=`Note ${cur.index+1} of ${cur.total}`
    $('guidedClose').textContent='Cancel render'
  }
  $('guidedTarget').textContent=cur.lyric
  $('guidedHint').textContent=cur.hint
  $('guidedToneBtn').hidden=cur.midi==null
  if(cur.midi!=null)$('guidedToneBtn').textContent=`Play pitch (${midiName(cur.midi)})`
  $('guidedCapture').disabled=gCleaning
  $('guidedSkip').disabled=gCleaning||gRec?.state==='recording'
  $('guidedCapture').innerHTML=gRec?.state==='recording'?'■ Stop':(gCleanedBytes?'<span class="dot"></span>Re-record':'<span class="dot"></span>Start recording')
}
function resetGuided(){
  stopKaraoke()
  clearGuidedPreview()
  gItems=buildGuidedPack($('guidedPack').value)
  gIdx=0;gDone=new Set();gSkipped=new Set();gGroup=uid()
  $('guidedError').hidden=true;$('guidedError').textContent=''
  $('karaokeNoteMsg').hidden=true;$('karaokeNoteMsg').textContent=''
  renderGuided()
}
function advanceGuided(){
  let next=-1
  for(let i=gIdx+1;i<gItems.length;i++)if(!gDone.has(i)&&!gSkipped.has(i)){next=i;break}
  if(next<0)for(let i=0;i<gItems.length;i++)if(!gDone.has(i)&&!gSkipped.has(i)){next=i;break}
  gIdx=next>=0?next:gItems.length
  renderGuided()
}
async function saveGuidedCurrent(){
  const cur=gItems[gIdx];if(!cur||!gCleanedBytes)return
  if(renderClip){
    const request=renderClip
    const button=$('guidedSaveNext')
    if(button.disabled)return
    button.disabled=true
    try{
      const id=await api.singSaveClip(gCleanedBytes)
      if(renderClip!==request)return
      const sd=singingData(),legacy=sd.clips.find(c=>c.id===request.voice)
      const clip={id,name:'Render · '+request.lyric,lyric:request.lyric,transcript:request.lyric,
        groupId:legacy?.groupId||gGroup,singerId:legacy?.singerId||request.voice}
      sd.clips.unshift(clip)
      try{await saveClipsChecked()}catch(err){sd.clips=sd.clips.filter(c=>c.id!==id);throw err}
      if(renderClip!==request)return
      request.savedId=id
      $('guidedDialog').close()
    }finally{button.disabled=false}
    return
  }
  let targetSingerId=$('guidedSinger').value||null
  if(targetSingerId===NEW_SINGER_VALUE){
    const created=addCustomSinger($('guidedNewSingerName').value)
    targetSingerId=created.id
    createdGuidedSingerId=created.id
    fillSingerSelect($('guidedSinger'),created.id,{allowUnassigned:true,allowNew:true})
    $('guidedNewSingerName').value='';updateGuidedNewSingerUI()
  }
  const prefix=$('guidedName').value.trim()||'Guided'
  const id=await api.singSaveClip(gCleanedBytes)
  const sd=singingData()
  sd.clips.push({id,name:`${prefix} · ${cur.lyric}`,lyric:$('guidedPack').value==='profile'?'sustain-'+cur.lyric:cur.lyric,groupId:gGroup,singerId:targetSingerId,transcript:cur.lyric})
  await saveClipsChecked()
  gDone.add(gIdx);gSkipped.delete(gIdx)
  clearGuidedPreview()
  drawSinging()
  advanceGuided()
}
async function startKaraoke(){
  if(karaokeRunning){stopKaraoke();renderGuided();return}
  if(phoneImporting||!gItems.length)return
  $('guidedError').hidden=true;$('guidedError').textContent=''
  $('karaokeNoteMsg').hidden=true;$('karaokeNoteMsg').textContent=''
  let targetSingerId=$('guidedSinger').value||null
  if(targetSingerId===NEW_SINGER_VALUE){
    const cleanName=$('guidedNewSingerName').value.trim()
    if(!cleanName){$('guidedError').textContent='Enter a name for the new singer.';$('guidedError').hidden=false;return}
    const created=addCustomSinger(cleanName)
    targetSingerId=created.id
    createdGuidedSingerId=created.id
    fillSingerSelect($('guidedSinger'),created.id,{allowUnassigned:true,allowNew:true})
    $('guidedNewSingerName').value='';updateGuidedNewSingerUI()
  }
  const mine=++karaokeToken
  const stopped=()=>mine!==karaokeToken||!$('guidedDialog').open
  const wait=ms=>new Promise(r=>setTimeout(r,ms))
  try{
    if(!await api.permission())throw Error('Allow microphone access in System Settings → Privacy & Security, then restart Studio.')
    if(stopped())return
    karaokeMicStream=await navigator.mediaDevices.getUserMedia({audio:{echoCancellation:false,noiseSuppression:false,autoGainControl:false,channelCount:1}})
    if(stopped()){releaseKaraokeMic();return}
    karaokeMicCtx=new AudioContext()
    await karaokeMicCtx.resume()
  }catch(err){
    releaseKaraokeMic()
    $('karaokeNoteMsg').textContent=String(err.message||err)
    $('karaokeNoteMsg').hidden=false
    return
  }
  karaokeRunning=true
  const pack=gItems,kind=$('guidedPack').value,group=gGroup
  const prefix=$('guidedName').value.trim()||'Guided'
  const shift=Number($('karaokeOctave').value)||0
  const tolerance=Number($('karaokePass').value)||60
  const headphones=Boolean($('karaokeHeadphones').checked)
  let queue=pack.map((_,i)=>i).filter(i=>!gDone.has(i))
  let misses=0,silent=0
  applyGuidedModeUI()
  try{
    while(queue.length&&!stopped()){
      const idx=queue[0]
      gIdx=idx
      const item=pack[idx]
      const targetMidi=item.midi==null?null:item.midi+shift
      karaokePhase='listen'
      renderGuided()
      $('karaokeHold').style.setProperty('--p','0%')
      $('karaokeDot').hidden=true
      setKaraokeCardState('Listen…',false)
      if(targetMidi!=null)playKaraokeTone(targetMidi,0.9)
      await wait(1200)
      if(stopped())break
      stopKaraokeTone()

      // Record 2.5 s raw PCM from microphone
      const chunks=[]
      const source=karaokeMicCtx.createMediaStreamSource(karaokeMicStream)
      const mute=karaokeMicCtx.createGain();mute.gain.value=0
      karaokeMicNode=karaokeMicCtx.createScriptProcessor(2048,1,1)
      karaokeMicNode.onaudioprocess=e=>{chunks.push(new Float32Array(e.inputBuffer.getChannelData(0)))}
      source.connect(karaokeMicNode);karaokeMicNode.connect(mute);mute.connect(karaokeMicCtx.destination)

      karaokePhase='sing'
      setKaraokeCardState('Sing and hold it',false)
      if(targetMidi!=null&&headphones)playKaraokeTone(targetMidi,2.0)
      const began=performance.now(),lengthMs=2500
      while(performance.now()-began<lengthMs&&!stopped()){
        await wait(60)
        if(stopped())break
        const pct=Math.min(100,((performance.now()-began)/lengthMs)*100)
        $('karaokeHold').style.setProperty('--p',pct.toFixed(1)+'%')
        if(targetMidi!=null&&chunks.length>=1){
          const tail=chunks.length>=2?Float32Array.from([...chunks[chunks.length-2],...chunks[chunks.length-1]]):chunks[chunks.length-1]
          const lp=livePitch(tail,karaokeMicCtx.sampleRate)
          if(lp!=null){
            const off=pitchOffset(lp,targetMidi)
            const clamped=Math.max(-2,Math.min(2,off))
            $('karaokeDot').hidden=false
            $('karaokeDot').style.left=(50+clamped*25)+'%'
            $('karaokeDot').classList.toggle('on-pitch',Math.abs(off)<=0.6)
          }else{
            $('karaokeDot').hidden=true
          }
        }
      }
      source.disconnect()
      if(karaokeMicNode){karaokeMicNode.disconnect();karaokeMicNode.onaudioprocess=null;karaokeMicNode=null}
      stopKaraokeTone()
      if(stopped())break

      const totalLen=chunks.reduce((sum,c)=>sum+c.length,0)
      const samples=new Float32Array(totalLen)
      let pos=0
      for(const c of chunks){samples.set(c,pos);pos+=c.length}
      const rate=karaokeMicCtx.sampleRate

      karaokePhase='checking'
      $('karaokeDot').hidden=true
      setKaraokeCardState('Checking…',false)
      let result=gradeTake(samples,rate,targetMidi,tolerance)
      if(result.passed){
        try{
          const rawWav=encodeMonoWav(samples,rate)
          const cleaned=await api.singCleanClip(rawWav)
          if(stopped())break
          if(kind==='profile'&&!(cleaned.voicedSeconds>=0.5)){
            result={passed:false,silent:false,message:'Hold the vowel a little longer.'}
          }else{
            const id=await api.singSaveClip(new Uint8Array(cleaned.bytes))
            if(stopped())break
            singingData().clips.push({
              id,
              name:`${prefix} · ${item.lyric}`,
              lyric:kind==='profile'?'sustain-'+item.lyric:item.lyric,
              groupId:group,
              singerId:targetSingerId,
              transcript:item.lyric
            })
            await saveClipsChecked()
            if(stopped())break
            gDone.add(idx);gSkipped.delete(idx)
            drawSinging()
          }
        }catch(err){
          result={passed:false,silent:false,message:String(err.message||err)}
        }
      }
      if(stopped())break
      karaokePhase='result'
      setKaraokeCardState(result.message,!result.passed)
      silent=result.silent?silent+1:0
      if(result.passed){
        queue.shift()
        misses=0
        if(gDone.size>=pack.length)gIdx=pack.length
      }else{
        misses++
        if(misses>=3&&queue.length>1){queue.push(queue.shift());misses=0}
      }
      await wait(result.passed?700:1500)
      if(stopped())break
      if(silent>=3){
        $('karaokeNoteMsg').textContent="Paused because I couldn't hear anything. Check the microphone, then start again."
        $('karaokeNoteMsg').hidden=false
        break
      }
    }
  }finally{
    if(mine===karaokeToken){
      stopKaraoke()
      applyGuidedModeUI()
    }
  }
}
async function importPhoneFile(file){
  if(!file||phoneImporting||karaokeRunning)return
  $('guidedError').hidden=true;$('guidedError').textContent=''
  const sel=$('guidedSinger').value
  const creatingNew=sel===NEW_SINGER_VALUE
  const newName=$('guidedNewSingerName').value.trim()
  if(creatingNew&&!newName){
    $('guidedError').textContent='Enter a name for the new singer.';$('guidedError').hidden=false;return
  }
  const destination=creatingNew?'new singer “'+newName+'”':sel?'“'+$('guidedSinger').selectedOptions[0].textContent+'”':'Unassigned'
  if(!confirm('Import this recording into '+destination+'?\nCancel to choose another singer.'))return
  const mine=++phoneImportToken
  const cancelled=()=>mine!==phoneImportToken||!$('guidedDialog').open
  phoneImporting=true
  $('phoneImportStatus').hidden=false
  $('phoneImportStatus').textContent='Reading the recording…'
  renderGuided()
  try{
    const bytes=new Uint8Array(await file.arrayBuffer())
    if(cancelled())return
    const parsed=await api.singReadPhone({bytes,name:file.name})
    if(cancelled())return
    let singerId=creatingNew?null:(sel||null)
    const notes=[]
    const reading=parsed.takes.find(t=>t.kind==='reading')
    if(reading){
      if(singerId&&data.voices.some(v=>v.id===singerId)){
        notes.push("Kept the singer's existing voice sample.")
      }else{
        try{
          const saved=await saveLongerSingerSample({
            targetSingerId:singerId,
            newName:singerId?null:newName,
            text:reading.text||'',
            wavBuf:new Uint8Array(reading.wav)
          })
          if(cancelled())return
          singerId=saved.id
          createdGuidedSingerId=saved.id
          notes.push('Saved the reading as the voice sample.')
        }catch{
          notes.push("The reading couldn't be saved.")
        }
      }
    }
    if(!singerId&&creatingNew){
      const created=addCustomSinger(newName)
      singerId=created.id
      createdGuidedSingerId=created.id
    }
    if(singerId){
      fillSingerSelect($('guidedSinger'),singerId,{allowUnassigned:true,allowNew:true})
      $('guidedNewSingerName').value='';updateGuidedNewSingerUI()
    }
    const clips=parsed.takes.filter(t=>t.kind!=='reading')
    const prefix=$('guidedName').value.trim()||'Phone'
    const group=uid()
    let savedCount=0
    for(let i=0;i<clips.length;i++){
      if(cancelled())return
      $('phoneImportStatus').textContent=`Cleaning ${i+1} of ${clips.length}…`
      const take=clips[i]
      let cleaned
      try{
        cleaned=await api.singCleanClip(new Uint8Array(take.wav))
      }catch(err){
        notes.push(`Skipped ${take.lyric}: ${err.message||err}`)
        continue
      }
      if(cancelled())return
      const id=await api.singSaveClip(new Uint8Array(cleaned.bytes))
      let saved=false
      try{
        if(cancelled())return
        singingData().clips.push({
          id,
          name:`${prefix} · ${take.lyric}`,
          lyric:take.lyric,
          groupId:group,
          singerId,
          transcript:take.lyric
        })
        await saveClipsChecked()
        saved=true
        savedCount++
      }finally{
        if(!saved){
          const sd=singingData()
          sd.clips=sd.clips.filter(c=>c.id!==id)
          await api.singDeleteClip(id)
        }
      }
    }
    if(cancelled())return
    notes.unshift(`Imported ${savedCount} of ${clips.length} clips.`)
    $('phoneImportStatus').textContent=notes.join(' ')
    draw();drawSinging()
  }catch(err){
    if(!cancelled()){
      $('phoneImportStatus').hidden=true
      $('guidedError').textContent=String(err.message||err)
      $('guidedError').hidden=false
    }
  }finally{
    if(mine===phoneImportToken){
      phoneImporting=false
      applyGuidedModeUI()
    }
  }
}
$('karaokeStartBtn').onclick=()=>startKaraoke()
$('karaokeOctave').onchange=()=>{if(!karaokeRunning)renderGuided()}
$('importPhoneBtn').onclick=()=>{
  if(karaokeRunning||phoneImporting)return
  if($('guidedSinger').value===NEW_SINGER_VALUE&&!$('guidedNewSingerName').value.trim()){
    $('guidedError').textContent='Enter a name for the new singer.';$('guidedError').hidden=false;return
  }
  $('phoneFile').click()
}
$('phoneFile').onchange=e=>{
  const f=e.target.files[0];e.target.value=''
  if(f)importPhoneFile(f)
}
async function saveGuidedLong(continueToSyllables){
  if(!guidedLongBuf)return
  $('guidedError').hidden=true
  try{
    const sel=$('guidedSinger').value
    const isNew=sel===NEW_SINGER_VALUE
    const voice=await saveLongerSingerSample({
      targetSingerId:isNew?null:sel,
      newName:isNew?$('guidedNewSingerName').value:null,
      text:$('guidedReadingText').value,
      wavBuf:guidedLongBuf
    })
    $('guidedNewSingerName').value=''
    guidedLongBuf=null;guidedLongDecoded=null
    $('guidedLongTrimmerHost').hidden=true;$('guidedLongTrimmerHost').replaceChildren()
    $('guidedLongWarning').hidden=true
    draw();drawSinging()
    if(continueToSyllables){
      guidedCaptureMode='karaoke'
      fillSingerSelect($('guidedSinger'),voice.id,{allowUnassigned:true,allowNew:true})
      resetGuided();applyGuidedModeUI()
    }else{
      $('guidedDialog').close()
    }
  }catch(err){
    $('guidedError').textContent=String(err.message||err);$('guidedError').hidden=false
  }
}
$('guidedSaveLong').onclick=()=>saveGuidedLong(false)
$('guidedSaveLongContinue').onclick=()=>saveGuidedLong(true)
function releaseGuidedRec(){
  cancelAnimationFrame(gFrame);gStream?.getTracks().forEach(t=>t.stop());gStream=null
  gCtx?.close();gCtx=null;$('guidedMeter').hidden=true
}
function openGuidedModal({pack=null,singerId=undefined}={}){
  stopClipPlayback();stopTrimAudio();stopKaraoke();ref.pause();$('player').pause()
  guidedCaptureMode='karaoke'
  guidedLongBuf=null;guidedLongDecoded=null;createdGuidedSingerId=null
  $('guidedNewSingerName').value=''
  $('guidedPromptSelect').value='0'
  $('guidedReadingText').value=READING_PROMPTS[0]
  $('guidedLongTrimmerHost').hidden=true;$('guidedLongTrimmerHost').replaceChildren()
  $('guidedLongWarning').hidden=true
  $('phoneImportStatus').hidden=true;$('phoneImportStatus').textContent=''
  if(pack)$('guidedPack').value=pack
  const targetSinger=singerId!==undefined?(singerId||''):(song().defaultClipId||allSingers()[0]?.id||NEW_SINGER_VALUE)
  fillSingerSelect($('guidedSinger'),targetSinger,{allowUnassigned:true,allowNew:true})
  resetGuided()
  applyGuidedModeUI()
  $('guidedDialog').showModal()
}
$('guidedClips').onclick=()=>openGuidedModal()
$('guidedPack').onchange=resetGuided
$('guidedSinger').onfocus=()=>{ $('guidedSinger').dataset.previous=$('guidedSinger').value }
$('guidedSinger').onchange=()=>{
  updateGuidedNewSingerUI()
  if(guidedCaptureMode==='long')return
  if(!['profile','songMissing'].includes($('guidedPack').value))return
  if($('guidedSinger').value&&$('guidedSinger').value===createdGuidedSingerId){createdGuidedSingerId=null;return}
  if(gRec?.state==='recording'||gCleaning||gCleanedBytes||karaokeRunning){$('guidedSinger').value=$('guidedSinger').dataset.previous||''; updateGuidedNewSingerUI(); $('guidedError').textContent='Finish or save the current recording before changing singer.'; $('guidedError').hidden=false;return}
  resetGuided()
}
$('guidedToneBtn').onclick=()=>{const cur=gItems[gIdx];if(cur?.midi!=null)playReferenceTone(cur.midi)}
$('guidedPlayCleaned').onclick=()=>{
  if(!gCleanedBytes)return
  if(!gAudio.paused){gAudio.pause();$('guidedPlayCleaned').innerHTML=icon('play');return}
  if(gAudio.src)URL.revokeObjectURL(gAudio.src)
  gAudio.src=URL.createObjectURL(new Blob([gCleanedBytes],{type:'audio/wav'}))
  gAudio.onended=()=>{$('guidedPlayCleaned').innerHTML=icon('play')}
  $('guidedPlayCleaned').innerHTML=icon('pause');gAudio.play()
}
$('guidedSaveNext').onclick=()=>saveGuidedCurrent().catch(e=>{$('guidedError').textContent=String(e.message||e);$('guidedError').hidden=false})
$('guidedSkip').onclick=()=>{if(gRec?.state==='recording'||gCleaning)return;gSkipped.add(gIdx);clearGuidedPreview();advanceGuided()}
$('guidedClose').onclick=()=>$('guidedDialog').close()
$('guidedCapture').onclick=async()=>{
  if(gRec?.state==='recording'){gRec.stop();return}
  clearGuidedPreview();$('guidedError').hidden=true
  try{
    if(!await api.permission())throw Error('Allow microphone access in System Settings → Privacy & Security, then restart Studio.')
    gStream=await navigator.mediaDevices.getUserMedia({audio:{echoCancellation:false,noiseSuppression:false,autoGainControl:false,channelCount:1}})
    if(!$('guidedDialog').open){releaseGuidedRec();return}
    gCtx=new AudioContext()
    const analyser=gCtx.createAnalyser(),samples=new Float32Array(2048)
    gCtx.createMediaStreamSource(gStream).connect(analyser)
    const chunks=[],rec=new MediaRecorder(gStream);gRec=rec
    rec.ondataavailable=e=>chunks.push(e.data)
    rec.onstop=async()=>{
      if(rec!==gRec)return
      releaseGuidedRec();gRec=null
      if(!$('guidedDialog').open)return
      if(guidedCaptureMode==='long'){
        try{
          const audio=await decode(new Blob(chunks,{type:rec.mimeType}))
          guidedLongDecoded=audio
          guidedLongStart=0;guidedLongEnd=Math.min(audio.duration,30.0)
          const validate=(st,en)=>{
            guidedLongStart=st;guidedLongEnd=en
            const kept=en-st
            if(kept<3.0||kept>30.4){
              $('guidedLongWarning').textContent=kept<3.0?'Keep at least 3 seconds — ideally 10 to 15.':'Trim this sample down to 30 seconds or less (10–15 s is ideal).'
              $('guidedLongWarning').hidden=false;guidedLongBuf=null
              $('guidedSaveLong').disabled=true;$('guidedSaveLongContinue').disabled=true;return
            }
            guidedLongBuf=wav(sliceAudioView(audio,st,en))
            $('guidedLongWarning').hidden=true
            $('guidedSaveLong').disabled=false;$('guidedSaveLongContinue').disabled=false
          }
          guidedLongTrimmer=createTrimmer($('guidedLongTrimmerHost'),{
            audio,start:guidedLongStart,end:guidedLongEnd,minLength:3.0,maxLength:30.0,label:'singer sample',onChange:validate
          })
          validate(guidedLongStart,guidedLongEnd)
          applyGuidedModeUI()
        }catch(err){
          $('guidedError').textContent=String(err.message||err);$('guidedError').hidden=false
        }
        return
      }
      gCleaning=true;$('guidedStatusRow').hidden=false;$('guidedStatus').textContent='Trimming silence and cleaning audio…';renderGuided()
      try{
        const raw=wav(await decode(new Blob(chunks,{type:rec.mimeType})))
        const res=await api.singCleanClip(raw)
        if(!$('guidedDialog').open){gCleaning=false;return}
        if(!renderClip&&$('guidedPack').value==='profile'&&!(res.voicedSeconds>=.5))throw Error('Hold one steady vowel for at least a second and try again.')
        gCleanedBytes=new Uint8Array(res.bytes)
        const pitch=res.midi?` · ${midiName(res.midi)}`:''
        $('guidedStatus').textContent=`Cleaned ${Number(res.duration||0).toFixed(2)} s${pitch} — peak normalized`
        $('guidedPlayCleaned').hidden=false;$('guidedSaveNext').hidden=false
        gCleaning=false
        if(!renderClip&&$('guidedAutoAdvance').checked)await saveGuidedCurrent()
        else renderGuided()
      }catch(err){
        gCleaning=false;$('guidedStatusRow').hidden=true
        $('guidedError').textContent=String(err.message||err);$('guidedError').hidden=false
        renderGuided()
      }
    }
    rec.start()
    $('guidedMeter').hidden=false
    if(guidedCaptureMode==='long')applyGuidedModeUI();else renderGuided()
    const t0=performance.now()
    const maxSec=guidedCaptureMode==='long'?30.0:6.0
    const limit=setTimeout(()=>{if(rec.state==='recording')rec.stop()},maxSec*1000)
    rec.addEventListener('stop',()=>clearTimeout(limit))
    const tick=()=>{
      if(rec.state!=='recording')return
      analyser.getFloatTimeDomainData(samples);wave($('guidedMeter'),samples)
      $('guidedCapture').textContent='■ Stop · '+((performance.now()-t0)/1000).toFixed(1)+' s'
      gFrame=requestAnimationFrame(tick)
    }
    tick()
  }catch(err){releaseGuidedRec();$('guidedError').textContent=String(err.message||err);$('guidedError').hidden=false}
}
$('guidedDialog').onclose=()=>{
  stopKaraoke()
  phoneImportToken++;phoneImporting=false
  if(renderClip){
    const request=renderClip
    renderClip=null
    $('guidedModeBar').hidden=false
    $('guidedSaveNext').textContent='Save & Next'
    if(request.savedId)api.singSupplyClip({token:request.token,id:request.savedId}).catch(e=>{problem(e);api.singStop()})
    else api.singStop().catch(problem)
  }
  if(gRec?.state==='recording')gRec.stop()
  gRec=null;releaseGuidedRec();clearGuidedPreview()
}

// Collapsible left & right side panes (persisted in localStorage)
let leftPaneCollapsed=localStorage.getItem('edkest.leftCollapsed')==='1'
let rightPaneCollapsed=localStorage.getItem('edkest.rightCollapsed')==='1'
function applyPaneCollapse(){
  for(const id of ['panel-narration','panel-singing']){
    const ws=$(id)
    if(!ws)continue
    ws.classList.toggle('left-collapsed',leftPaneCollapsed)
    ws.classList.toggle('right-collapsed',rightPaneCollapsed)
  }
}
document.querySelectorAll('[data-toggle-pane]').forEach(btn=>btn.onclick=()=>{
  if(btn.dataset.togglePane==='left'){
    leftPaneCollapsed=!leftPaneCollapsed
    localStorage.setItem('edkest.leftCollapsed',leftPaneCollapsed?'1':'0')
  }else{
    rightPaneCollapsed=!rightPaneCollapsed
    localStorage.setItem('edkest.rightCollapsed',rightPaneCollapsed?'1':'0')
  }
  applyPaneCollapse()
})
document.querySelectorAll('[data-click]').forEach(btn=>btn.onclick=()=>{
  const target=$(btn.dataset.click)
  if(target&&!target.disabled)target.click()
})
applyPaneCollapse()

// Unfocus active input/textarea/select when clicking outside it
document.addEventListener('pointerdown',e=>{
  const active=document.activeElement
  if(!active||!active.matches('input,textarea,select,[contenteditable="true"]'))return
  const hit=e.target
  if(hit?.closest?.('input,textarea,select,[contenteditable="true"]'))return
  if(active.id&&hit?.closest?.(`label[for="${CSS.escape(active.id)}"]`))return
  active.blur()
},true)

// Spacebar playback for active area (ignored in text inputs, selects, dialogs, setup)
window.addEventListener('keydown',e=>{
  if(e.code!=='Space'||e.repeat||e.metaKey||e.ctrlKey||e.altKey)return
  if($('setupView')&&!$('setupView').hidden)return
  if(document.querySelector('dialog[open]'))return
  const el=document.activeElement
  if(el&&(el.matches('input,textarea,select,summary,[contenteditable="true"]')||(el.matches('button')&&el.matches(':focus-visible'))))return
  if(activeWorkspace==='singing'){
    e.preventDefault()
    if(activeSingingArea==='backing')backingTrimmer?.togglePlay?.()
    else if(activeSingingArea==='clips')toggleClipSequencePlayback()
    else $('rollPlay').click()
  }else if(!$('player').hidden){
    e.preventDefault()
    $('player').paused?$('player').play():$('player').pause()
  }
})

window.addEventListener('beforeunload',()=>{
  if(data&&dirty&&typeof api.saveSync==='function'){
    try{api.saveSync(structuredClone(data));dirty=false}catch{}
  }
})
if(typeof api.onSetupLog==='function'){
  api.onSetupLog(text=>{
    const log=$('setupLog')
    log.hidden=false
    log.textContent=(log.textContent+text).slice(-6000)
    log.scrollTop=log.scrollHeight
  })
}
$('runSetupBtn').onclick=async()=>{
  const btn=$('runSetupBtn')
  btn.disabled=true;btn.textContent='Setting Up…'
  $('setupLog').hidden=false;$('setupLog').textContent=''
  try{
    const res=await api.runSetup()
    if(res.ready){
      $('setupView').hidden=true
      if(data)draw()
    }else{
      problem(`Setup stopped with code ${res.code}. Check the log above.`)
    }
  }catch(e){problem(e)}
  finally{btn.disabled=false;btn.textContent='Set Up'}
}
async function bootstrap(){
  if(typeof api.runtimeStatus==='function'){
    const status=await api.runtimeStatus()
    $('setupView').hidden=!!status.ready
  }
  const s=await api.init()
  const notice=s.recoveredMessage
  delete s.recoveredMessage
  data=s
  draw()
  if(notice)problem(notice)
}
bootstrap().catch(problem)
