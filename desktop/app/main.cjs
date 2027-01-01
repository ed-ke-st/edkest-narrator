const {app,BrowserWindow,ipcMain,dialog,shell,systemPreferences,powerSaveBlocker,clipboard}=require('electron')
const fs=require('node:fs'),path=require('node:path'),{spawn}=require('node:child_process')
const {randomUUID}=require('node:crypto'),{createInterface}=require('node:readline')
const {readPhonePayload}=require('./phone.cjs')
const {join}=path
const local=join(app.getPath('appData'),'EdKest Narrator')
const engine=app.isPackaged?process.resourcesPath:join(__dirname,'..','..','engine')
const voices=join(local,'Voices'),out=join(local,'Takes')
const singingRoot=join(local,'Singing')
const singClips=join(singingRoot,'Clips'),singBacking=join(singingRoot,'Backing'),singTakes=join(singingRoot,'Takes')
const python=join(local,'Runtime','bin','python')
const state=join(local,'Projects.json')
const stateBackup=join(local,'Projects.backup.json')
const read=f=>fs.readFileSync(f,'utf8').trim()
const BACKING_EXTS=new Set(['wav','mp3','m4a','aac','flac','aiff','ogg'])
let win,job,singJob,setupProc
function defaultState(){
  const scripts={
    en:['I meant to take a five-minute walk. Then I saw a very interesting door.'],
    ru:['Я собирался прогуляться минут пять. А потом увидел одну очень интересную дверь.']
  }
  return {voices:[],projects:[{title:'First reading',scripts,lang:'en',
    voice:null,index:0,pace:1,pause:.45,take:1}],current:0}
}
function validState(s){
  return Boolean(s&&typeof s==='object'&&Array.isArray(s.projects)&&s.projects.length&&Array.isArray(s.voices)
    &&s.projects.every(p=>p&&typeof p==='object'&&p.scripts&&typeof p.scripts==='object'))
}
function saveState(s){
  if(!validState(s))throw Error('Invalid project')
  const data=JSON.stringify(s)
  if(fs.existsSync(state)){
    try{
      const existing=fs.readFileSync(state)
      if(validState(JSON.parse(existing.toString('utf8').trim()))){
        fs.writeFileSync(stateBackup+'.tmp',existing,{mode:0o600})
        fs.renameSync(stateBackup+'.tmp',stateBackup)
      }
    }catch{}
  }
  fs.writeFileSync(state+'.tmp',data,{mode:0o600})
  fs.renameSync(state+'.tmp',state)
}
function loadState(){
  if(!fs.existsSync(state))return defaultState()
  try{
    const parsed=JSON.parse(read(state))
    if(validState(parsed))return parsed
  }catch{}
  const corrupt=join(local,`Projects.corrupt-${Date.now()}.json`)
  try{fs.renameSync(state,corrupt)}catch{}
  if(fs.existsSync(stateBackup)){
    try{
      const backup=JSON.parse(read(stateBackup))
      if(validState(backup)){
        saveState(backup)
        return {...backup,recoveredMessage:'Recovered your projects from backup after Projects.json could not be read. A copy of the damaged file was kept in Application Support.'}
      }
    }catch{}
  }
  return {...defaultState(),recoveredMessage:'Started a fresh project because Projects.json could not be read. A copy of the damaged file was kept in Application Support.'}
}
function runtimeReady(){
  if(!fs.existsSync(python))return false
  const req=join(engine,'requirements.txt')
  const ready=join(local,'Runtime','.ready')
  if(fs.existsSync(req)){
    if(!fs.existsSync(ready))return false
    try{return fs.readFileSync(req).equals(fs.readFileSync(ready))}catch{return false}
  }
  return true
}
function getHistory(){
  return fs.readdirSync(out,{withFileTypes:true}).filter(x=>x.isDirectory() && /^\d{13}  /.test(x.name))
    .sort((a,b)=>b.name.localeCompare(a.name)).flatMap(x=>{
      try{return [{...JSON.parse(read(join(out,x.name,'Take.json'))),folder:x.name}]}catch{return []}
    })
}
function output(folder,ext='mp3'){
  if(!['mp3','wav'].includes(ext)||!getHistory().some(x=>x.folder===folder)) throw Error('Recording unavailable')
  return join(out,folder,'Reading.'+ext)
}
function validId(id){return typeof id==='string'&&/^[a-z0-9-]{1,60}$/.test(id)}
function validWav(bytes,maxBytes,message){
  const buf=Buffer.from(bytes)
  if(buf.length<44||buf.length>maxBytes||buf.toString('ascii',0,4)!=='RIFF'||buf.toString('ascii',8,12)!=='WAVE')throw Error(message)
  return buf
}
function validTakeFolder(folder){
  if(typeof folder!=='string'||!/^\d{13}  [^/\\]+$/.test(folder)||folder.includes('..'))throw Error('Invalid take folder')
  const full=join(singTakes,folder)
  if(!fs.existsSync(full))throw Error('Singing take unavailable')
  return full
}
function invoke(name,fn){
  ipcMain.handle(name,(e,...args)=>{
    if(!win||e.sender!==win.webContents||e.senderFrame!==win.webContents.mainFrame) throw Error('Wrong window')
    return fn(...args)
  })
}
function cancel(){
  if(job && job.exitCode===null){job.stopping=true;try{process.kill(-job.pid,'SIGTERM')}catch{}}
}
function cancelSinging(){
  if(singJob && singJob.exitCode===null){singJob.stopping=true;try{process.kill(-singJob.pid,'SIGTERM')}catch{}}
}
function runPythonJson(args,payload){
  return new Promise((resolve,reject)=>{
    const env={...process.env,PATH:'/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin',PYTHONUNBUFFERED:'1',DO_NOT_TRACK:'1'}
    delete env.PYTHONPATH;delete env.PYTHONHOME
    const child=spawn(python,['-B',join(engine,'singing.py'),...args],{cwd:local,env:{...env,EDKEST_HOME:local}})
    let stdout='',stderr=''
    child.stdout.on('data',d=>{stdout+=d})
    child.stderr.on('data',d=>{stderr=(stderr+d).slice(-1800)})
    child.on('error',reject)
    child.stdin.on('error',()=>{})
    child.on('close',code=>{
      try{
        const line=stdout.trim().split('\n').pop()||'{}'
        const parsed=JSON.parse(line)
        if(code!==0||parsed.error)return reject(Error(parsed.error||stderr||'Singing engine failed.'))
        resolve(parsed)
      }catch{
        reject(Error(stderr||'Singing engine failed.'))
      }
    })
    child.stdin.end(JSON.stringify(payload))
  })
}
function connect(){
  invoke('init',loadState)
  // Copied here so the page needs no clipboard permission.
  invoke('copyMarkerPrompt',()=>clipboard.writeText(read(join(engine,'marker-prompt.txt'))))
  invoke('save',saveState)
  if(typeof ipcMain.on==='function'){
    ipcMain.on('saveSync',(e,s)=>{
      try{
        if(!win||e.sender!==win.webContents||e.senderFrame!==win.webContents.mainFrame)throw Error('Wrong window')
        saveState(s)
        e.returnValue=true
      }catch(err){
        e.returnValue=String(err?.message||err)
      }
    })
  }
  invoke('runtimeStatus',()=>({ready:runtimeReady(),running:!!setupProc}))
  invoke('runSetup',()=>new Promise(resolve=>{
    if(setupProc)return resolve({ready:runtimeReady(),running:true,code:-1})
    const script=join(engine,'setup.zsh')
    if(!fs.existsSync(script))return resolve({ready:false,code:1,error:'Missing setup.zsh'})
    const child=spawn('/bin/zsh',[script],{cwd:local})
    setupProc=child
    const emit=chunk=>win?.webContents.send('setupLog',String(chunk))
    child.stdout.on('data',emit)
    child.stderr.on('data',emit)
    child.on('error',e=>emit(e.message+'\n'))
    child.on('close',code=>{
      setupProc=null
      resolve({ready:runtimeReady(),code:code??1})
    })
  }))
  invoke('permission',()=>systemPreferences.askForMediaAccess('microphone'))
  invoke('record',(bytes,preferredId)=>{
    const buf=validWav(bytes,1500000,'Use a voice sample of 3–30 seconds.')
    const usePreferred=typeof preferredId==='string'&&validId(preferredId)&&!fs.existsSync(join(voices,preferredId+'.wav'))
    const id=usePreferred?preferredId:randomUUID()
    fs.writeFileSync(join(voices,id+'.wav'),buf,{flag:'wx',mode:0o600})
    return id
  })
  invoke('replaceVoice',(id,bytes)=>{
    if(!validId(id))throw Error('Invalid voice ID')
    const buf=validWav(bytes,1500000,'Use a voice sample of 3–30 seconds.')
    const target=join(voices,id+'.wav')
    fs.writeFileSync(target+'.tmp',buf,{mode:0o600})
    fs.renameSync(target+'.tmp',target)
    return id
  })
  invoke('voice',id=>{
    if(!validId(id))throw Error('Invalid voice ID')
    return fs.readFileSync(join(voices,id+'.wav'))
  })
  invoke('history',getHistory)
  invoke('plan',request=>new Promise((resolve,reject)=>{
    if(typeof request?.text!=='string'||request.text.length>400000)return reject(Error('Split this chapter into shorter sections.'))
    const child=spawn(python,['-B',join(engine,'render.py'),'--plan'],{cwd:local})
    let output=''
    child.stdout.on('data',chunk=>{output+=chunk})
    child.on('error',reject)
    child.stdin.on('error',reject)
    child.on('close',code=>{
      try{
        const result=JSON.parse(output)
        if(code!==0)throw Error(result.error||'Could not split this chapter.')
        resolve(result)
      }catch(error){reject(error)}
    })
    child.stdin.end(JSON.stringify(request))
  }))
  invoke('listen',folder=>fs.readFileSync(output(folder)))
  invoke('reveal',folder=>folder?shell.showItemInFolder(output(folder)):shell.openPath(out))
  invoke('exportFile',async(folder,ext)=>{
    const source=output(folder,ext)
    const {filePath,canceled}=await dialog.showSaveDialog(win,{defaultPath:folder.slice(15)+'.'+ext,filters:[{name:ext.toUpperCase(),extensions:[ext]}]})
    if(!canceled){fs.copyFileSync(source,filePath);shell.showItemInFolder(filePath)}
  })
  // Singing IPC handlers
  invoke('singAnalyze',async request=>{
    if(request.kind==='backing'){
      const file=request.file
      if(typeof file!=='string'||!/^[a-z0-9-]{1,60}\.(wav|mp3|m4a|aac|flac|aiff|ogg)$/.test(file))throw Error('Invalid backing file')
      return runPythonJson(['--analyze'],{kind:'backing',source:join(singBacking,file)})
    }
    if(!['voice','clip'].includes(request.kind))throw Error('Invalid audio type')
    const bytes=validWav(request.bytes,8000000,'Choose a shorter recording to analyze.')
    const temp=join(singingRoot,randomUUID()+'.wav')
    fs.writeFileSync(temp,bytes,{flag:'wx',mode:0o600})
    try{return await runPythonJson(['--analyze'],{kind:request.kind,source:temp})}
    finally{fs.unlinkSync(temp)}
  })
  invoke('singMelody',async request=>{
    const m4a=request.m4a===true
    const bytes=m4a?Buffer.from(request.bytes):validWav(request.bytes,8640044,'Use a guide of at most three minutes.')
    if(m4a&&(bytes.length>32*1024*1024||bytes.toString('ascii',4,8)!=='ftyp')){
      throw Error('Choose a valid M4A guide up to 32 MB.')
    }
    const temp=join(singingRoot,randomUUID()+(m4a?'.m4a':'.wav'))
    fs.writeFileSync(temp,bytes,{flag:'wx',mode:0o600})
    try{return await runPythonJson(['--melody'],{source:temp,bpm:request.bpm,offset:request.offset,beatGrid:request.beatGrid})}
    finally{fs.unlinkSync(temp)}
  })
  invoke('singRegions',async bytes=>{
    const audio=validWav(bytes,8640044,'Use a recording of at most three minutes.')
    const temp=join(singingRoot,randomUUID()+'.wav')
    fs.writeFileSync(temp,audio,{flag:'wx',mode:0o600})
    try{return await runPythonJson(['--clip-regions'],{source:temp})}
    finally{fs.unlinkSync(temp)}
  })
  invoke('singAlignRegions',async ({bytes,text}={})=>{
    if(typeof text!=='string'||!text.trim()||text.length>2000)throw Error('Enter a reviewed transcript up to 2,000 characters.')
    const audio=validWav(bytes,8640044,'Use a recording of at most three minutes.')
    fs.mkdirSync(singingRoot,{recursive:true,mode:0o700})
    const temp=join(singingRoot,randomUUID()+'.wav')
    fs.writeFileSync(temp,audio,{flag:'wx',mode:0o600})
    try{return await runPythonJson(['--align-regions'],{source:temp,text:text.trim()})}
    finally{fs.unlinkSync(temp)}
  })
  invoke('singCleanClip',async bytes=>{
    const audio=validWav(bytes,1500000,'Keep syllable clips under 10 seconds.')
    fs.mkdirSync(singingRoot,{recursive:true,mode:0o700})
    const id=randomUUID()
    const tempIn=join(singingRoot,id+'-in.wav')
    const tempOut=join(singingRoot,id+'-out.wav')
    fs.writeFileSync(tempIn,audio,{flag:'wx',mode:0o600})
    try{
      const meta=await runPythonJson(['--clean-clip'],{source:tempIn,output:tempOut})
      const cleaned=fs.readFileSync(tempOut)
      return {...meta,bytes:cleaned}
    }finally{
      try{if(fs.existsSync(tempIn))fs.unlinkSync(tempIn)}catch{}
      try{if(fs.existsSync(tempOut))fs.unlinkSync(tempOut)}catch{}
    }
  })
  invoke('singTranscript',async bytes=>{
    const audio=validWav(bytes,8640044,'Use a recording of at most three minutes.')
    const temp=join(singingRoot,randomUUID()+'.wav')
    fs.writeFileSync(temp,audio,{flag:'wx',mode:0o600})
    try{return await runPythonJson(['--transcript'],{source:temp})}
    finally{fs.unlinkSync(temp)}
  })
  invoke('singLyrics',request=>runPythonJson(['--lyrics'],request))
  invoke('singCompose',request=>{
    const file=request?.backingFile
    if(typeof file!=='string'||!/^[a-z0-9-]{1,60}\.(wav|mp3|m4a|aac|flac|aiff|ogg)$/.test(file))throw Error('Import a backing track first.')
    return runPythonJson(['--compose'],{...request,backing:join(singBacking,file)})
  })
  invoke('singMelodyPreview',async request=>{
    const file=request?.backingFile
    if(typeof file!=='string'||!/^[a-z0-9-]{1,60}\.(wav|mp3|m4a|aac|flac|aiff|ogg)$/.test(file))throw Error('Import a backing track first.')
    fs.mkdirSync(singingRoot,{recursive:true,mode:0o700})
    const tempOut=join(singingRoot,randomUUID()+'-melody-preview.wav')
    try{
      await runPythonJson(['--melody-preview'],{...request,backing:join(singBacking,file),output:tempOut})
      return fs.readFileSync(tempOut)
    }finally{
      try{if(fs.existsSync(tempOut))fs.unlinkSync(tempOut)}catch{}
    }
  })
  invoke('singReadPhone',payload=>readPhonePayload(payload||{}))
  invoke('singTiming',request=>{
    if(request.matchBacking||request.gridOnly){
      const file=request.backingFile
      if(typeof file!=='string'||!/^[a-z0-9-]{1,60}\.(wav|mp3|m4a|aac|flac|aiff|ogg)$/.test(file))throw Error('Invalid backing file')
      request.backing=join(singBacking,file)
    }
    return runPythonJson(['--timing'],request)
  })
  invoke('singSaveClip',bytes=>{
    const buf=validWav(bytes,1500000,'Keep syllable clips under 10 seconds.')
    fs.mkdirSync(singClips,{recursive:true,mode:0o700})
    const id=randomUUID()
    fs.writeFileSync(join(singClips,id+'.wav'),buf,{flag:'wx',mode:0o600})
    return id
  })
  invoke('singReplaceClip',(id,bytes)=>{
    if(!validId(id))throw Error('Invalid clip ID')
    const buf=validWav(bytes,1500000,'Keep syllable clips under 10 seconds.')
    fs.mkdirSync(singClips,{recursive:true,mode:0o700})
    const target=join(singClips,id+'.wav')
    fs.writeFileSync(target+'.tmp',buf,{mode:0o600})
    fs.renameSync(target+'.tmp',target)
    return id
  })
  invoke('singClip',id=>{
    if(!validId(id))throw Error('Invalid clip ID')
    return fs.readFileSync(join(singClips,id+'.wav'))
  })
  invoke('singDeleteClip',async id=>{
    if(!validId(id))throw Error('Invalid clip ID')
    const target=join(singClips,id+'.wav')
    if(fs.existsSync(target))await shell.trashItem(target)
  })
  invoke('singSaveBacking',({bytes,ext})=>{
    const cleanExt=String(ext||'wav').toLowerCase().replace(/[^a-z0-9]/g,'')
    if(!BACKING_EXTS.has(cleanExt))throw Error('Unsupported backing track format.')
    const buf=Buffer.from(bytes)
    if(buf.length<44||buf.length>80000000)throw Error('Choose a backing track under 80 MB.')
    fs.mkdirSync(singBacking,{recursive:true,mode:0o700})
    const file=randomUUID()+'.'+cleanExt
    fs.writeFileSync(join(singBacking,file),buf,{flag:'wx',mode:0o600})
    return file
  })
  invoke('singBacking',file=>{
    if(typeof file!=='string'||!/^[a-z0-9-]{1,60}\.(wav|mp3|m4a|aac|flac|aiff|ogg)$/.test(file))throw Error('Invalid backing file')
    return fs.readFileSync(join(singBacking,file))
  })
  invoke('singSupplyClip',({token,id})=>{
    if(!validId(id)||!token||singJob?.clipToken!==token||singJob.stopping)throw Error('This render is no longer waiting.')
    const file=join(singClips,id+'.wav')
    if(!fs.existsSync(file))throw Error('Save the recording before resuming.')
    singJob.clipToken=null
    singJob.stdin.write(JSON.stringify({token,path:file})+'\n')
  })
  invoke('singRender',async spec=>{
    if(!spec?.score||typeof spec.score!=='object')throw Error('Missing score.')
    if(typeof spec.backingFile!=='string'||!/^[a-z0-9-]{1,60}\.(wav|mp3|m4a|aac|flac|aiff|ogg)$/.test(spec.backingFile))throw Error('Import a backing track first.')
    fs.mkdirSync(singTakes,{recursive:true,mode:0o700})
    const slug=String(spec.title||'Song').replace(/[^\w -]/g,'').trim().slice(0,40)||'Song'
    const folder=`${Date.now()}  ${slug}`
    const outputDir=join(singTakes,folder)
    const voicesMap=Object.create(null)
    for(const [voiceKey,lyrics] of Object.entries(spec.score.voices||{})){
      if(!validId(voiceKey))throw Error('Invalid singer ID.')
      voicesMap[voiceKey]=Object.create(null)
      for(const [lyric,id] of Object.entries(lyrics||{})){
        if(!validId(id))throw Error('Invalid clip ID in score.')
        voicesMap[voiceKey][lyric]=join(singClips,id+'.wav')
      }
    }
    const references=Object.create(null)
    for(const [id,text] of Object.entries(spec.references||{})){
      if(!validId(id)||typeof text!=='string')throw Error('Invalid singer reference.')
      references[id]={audio:join(voices,id+'.wav'),text}
    }
    for(const [id,clips] of Object.entries(voicesMap)){
      const entries=Object.entries(clips)
      if(entries.length && !references[id]){
        const [text,audio]=entries.find(([,file])=>file===join(singClips,id+'.wav'))||entries[0]
        references[id]={audio,text}
      }
    }
    const score={...spec.score,voices:voicesMap,references}
    const payload={
      score,
      baseDir:singClips,
      backing:join(singBacking,spec.backingFile),
      output:outputDir
    }
    return new Promise((resolve,reject)=>{
      if(singJob)return reject(Error('A singing render is already running.'))
      const env={...process.env,PATH:'/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin',PYTHONUNBUFFERED:'1',DO_NOT_TRACK:'1'}
      delete env.PYTHONPATH;delete env.PYTHONHOME
      const child=spawn(python,['-B',join(engine,'singing.py'),'--interactive'],{cwd:local,env:{...env,EDKEST_HOME:local},detached:true})
      singJob=child
      const blocker=powerSaveBlocker.start('prevent-app-suspension')
      let stdout='',stderr=''
      let pending=''
      child.stdout.setEncoding('utf8')
      child.stdout.on('data',d=>{
        const lines=(pending+d).split('\n')
        pending=lines.pop()
        for(const line of lines){
          if(!line.trim())continue
          stdout=line
          let event
          try{event=JSON.parse(line)}catch{continue}
          if(event.event==='needClip'&&!child.stopping){
            child.clipToken=event.token
            win?.webContents.send('singNeedClip',event)
          }
        }
      })
      child.stderr.on('data',d=>{stderr=(stderr+d).slice(-1800)})
      child.on('error',e=>{stderr=e.message})
      child.stdin.on('error',()=>{})
      child.on('close',code=>{
        powerSaveBlocker.stop(blocker)
        singJob=null
        if(child.stopping){
          if(!fs.existsSync(join(outputDir,'Mix.wav'))&&fs.existsSync(outputDir)){
            try{fs.rmSync(outputDir,{recursive:true,force:true})}catch{}
          }
          return resolve({cancelled:true})
        }
        try{
          const line=stdout.trim().split('\n').pop()||'{}'
          const parsed=JSON.parse(line)
          if(code!==0||parsed.error)return reject(Error(parsed.error||stderr||'Singing engine failed.'))
          resolve({folder,seconds:parsed.seconds||0,noteSources:parsed.noteSources||[]})
        }catch{
          reject(Error(stderr||'Singing engine failed.'))
        }
      })
      child.stdin.write(JSON.stringify(payload)+'\n')
    })
  })
  invoke('pickPath',async({mode='file',title='',filters,defaultPath}={})=>{
    const properties=mode==='dir'?['openDirectory']:['openFile']
    const opts={title:String(title||''),properties}
    if(Array.isArray(filters)&&filters.length)opts.filters=filters
    if(typeof defaultPath==='string'&&defaultPath)opts.defaultPath=defaultPath
    const res=await dialog.showOpenDialog(win,opts)
    if(res.canceled||!res.filePaths?.length)return null
    const chosen=res.filePaths[0]
    if(mode==='dir'){
      const candidates=[
        join(path.dirname(chosen),'seed-vc-env','bin','python'),
        join(chosen,'.venv','bin','python'),
      ]
      let autoPython=''
      for(const c of candidates){
        try{
          if(fs.statSync(c).isFile()){
            fs.accessSync(c,fs.constants.X_OK)
            autoPython=c
            break
          }
        }catch{}
      }
      return {path:chosen,autoPython}
    }
    return {path:chosen}
  })
  invoke('singRefineSeedVC',async spec=>{
    if(!spec||typeof spec!=='object')throw Error('Missing refinement settings.')
    const seedvcDir=typeof spec.seedvcDir==='string'?spec.seedvcDir.trim():''
    const seedvcPython=typeof spec.seedvcPython==='string'?spec.seedvcPython.trim():''
    if(!seedvcDir||!seedvcPython)throw Error('Choose your external Seed-VC folder and Python executable first.')
    if(!fs.existsSync(join(seedvcDir,'inference.py')))throw Error('Selected Seed-VC folder does not contain inference.py.')
    try{
      if(!fs.statSync(seedvcPython).isFile())throw Error('Seed-VC Python is not a file.')
      fs.accessSync(seedvcPython,fs.constants.X_OK)
    }catch{throw Error('Seed-VC Python executable was not found or is not executable.')}
    if(typeof spec.backingFile!=='string'||!/^[a-z0-9-]{1,60}\.(wav|mp3|m4a|aac|flac|aiff|ogg)$/.test(spec.backingFile))throw Error('Import a backing track first.')
    const backingPath=join(singBacking,spec.backingFile)
    if(!fs.existsSync(backingPath))throw Error('Backing track file is missing.')
    const targetId=spec.targetVoiceId
    if(!validId(targetId))throw Error('Choose a default singer first.')
    let targetVoice=join(voices,targetId+'.wav')
    if(!fs.existsSync(targetVoice))targetVoice=join(singClips,targetId+'.wav')
    if(!fs.existsSync(targetVoice))throw Error('Target singer audio file is missing.')
    let sourceVocal=''
    if(typeof spec.guidePath==='string'&&spec.guidePath.trim()){
      sourceVocal=spec.guidePath.trim()
      if(!fs.existsSync(sourceVocal)||!fs.statSync(sourceVocal).isFile())throw Error('Selected guide vocal file is missing.')
    }else if(typeof spec.lastFolder==='string'&&spec.lastFolder){
      const dir=validTakeFolder(spec.lastFolder)
      sourceVocal=join(dir,'Vocal.wav')
      if(!fs.existsSync(sourceVocal))throw Error('Render a vocal stem or choose a guide vocal first.')
    }else{
      throw Error('Render a vocal stem or choose a guide vocal first.')
    }
    fs.mkdirSync(singTakes,{recursive:true,mode:0o700})
    const slug=String(spec.title||'Song').replace(/[^\w -]/g,'').trim().slice(0,32)||'Song'
    const folder=`${Date.now()}  ${slug}-seedvc`
    const outputDir=join(singTakes,folder)
    const payload={
      sourceVocal,
      targetVoice,
      backing:backingPath,
      output:outputDir,
      seedvcPython,
      seedvcDir,
      steps:Math.max(4,Math.min(100,Math.round(Number(spec.steps)||35))),
      semiToneShift:Math.max(-12,Math.min(12,Math.round(Number(spec.semiToneShift)||0))),
      cfgRate:0.7,
      backingStart:Number(spec.backingStart)||0,
      backingGain:spec.backingGain!=null?Number(spec.backingGain):0.7,
      vocalGain:spec.vocalGain!=null?Number(spec.vocalGain):1.0,
      offline:spec.offline!==false
    }
    if(spec.backingEnd!=null&&Number(spec.backingEnd)>payload.backingStart)payload.backingEnd=Number(spec.backingEnd)
    return new Promise((resolve,reject)=>{
      if(singJob)return reject(Error('A singing render is already running.'))
      const env={...process.env,PATH:'/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin',PYTHONUNBUFFERED:'1',DO_NOT_TRACK:'1'}
      delete env.PYTHONPATH;delete env.PYTHONHOME
      const child=spawn(python,['-B',join(engine,'singing.py'),'--refine-seedvc'],{cwd:local,env:{...env,EDKEST_HOME:local},detached:true})
      singJob=child
      const blocker=powerSaveBlocker.start('prevent-app-suspension')
      let stdout='',stderr=''
      child.stdout.on('data',d=>{stdout+=d})
      child.stderr.on('data',d=>{stderr=(stderr+d).slice(-1800)})
      child.on('error',e=>{stderr=e.message})
      child.stdin.on('error',()=>{})
      child.on('close',code=>{
        powerSaveBlocker.stop(blocker)
        singJob=null
        if(child.stopping){
          if(!fs.existsSync(join(outputDir,'Mix.wav'))&&fs.existsSync(outputDir)){
            try{fs.rmSync(outputDir,{recursive:true,force:true})}catch{}
          }
          return resolve({cancelled:true})
        }
        try{
          const line=stdout.trim().split('\n').pop()||'{}'
          const parsed=JSON.parse(line)
          if(parsed.cancelled)return resolve({cancelled:true})
          if(code!==0||parsed.error)return reject(Error(parsed.error||stderr||'Seed-VC refinement failed.'))
          resolve({folder,seconds:parsed.seconds||0,refined:true})
        }catch{
          reject(Error(stderr||'Seed-VC refinement failed.'))
        }
      })
      child.stdin.end(JSON.stringify(payload))
    })
  })
  invoke('singStop',cancelSinging)
  invoke('singAudio',(folder,stem)=>{
    if(stem!=='mix'&&stem!=='vocal')throw Error('Invalid stem')
    const dir=validTakeFolder(folder)
    return fs.readFileSync(join(dir,stem==='vocal'?'Vocal.wav':'Mix.wav'))
  })
  invoke('singExport',async(folder,stem,ext)=>{
    if((stem!=='mix'&&stem!=='vocal')||!['wav','mp3'].includes(ext))throw Error('Invalid export')
    const dir=validTakeFolder(folder)
    const name=stem==='vocal'?'Vocal':'Mix'
    const source=join(dir,name+'.wav')
    const {filePath,canceled}=await dialog.showSaveDialog(win,{
      defaultPath:`${folder.slice(15)} ${name}.${ext}`,
      filters:[{name:ext.toUpperCase(),extensions:[ext]}]
    })
    if(canceled)return
    if(ext==='wav')fs.copyFileSync(source,filePath)
    else await runPythonJson(['--export'],{source,dest:filePath,title:`${folder.slice(15)} ${name}`})
    shell.showItemInFolder(filePath)
  })
  invoke('singReveal',folder=>folder?shell.showItemInFolder(join(validTakeFolder(folder),'Mix.wav')):shell.openPath(singTakes))
  invoke('stop',cancel)
  invoke('start',async spec=>{
    if(spec?.mode==='passage'){
      const ext=spec.format
      if(!['wav','mp3'].includes(ext)||!Number.isSafeInteger(spec.onlyIndex)||spec.onlyIndex<0)throw Error('Invalid passage export')
      const {filePath,canceled}=await dialog.showSaveDialog(win,{
        defaultPath:'Passage '+(spec.onlyIndex+1)+'.'+ext,filters:[{name:ext.toUpperCase(),extensions:[ext]}]
      })
      if(canceled)return null
      if(path.extname(filePath).toLowerCase()!=='.'+ext)throw Error('Use the selected file extension.')
      spec={...spec,destination:filePath}
    }
    return new Promise((resolve,reject)=>{
      if(!spec?.voice||!spec.transcript?.trim())return reject(Error('Choose a voice with a transcript.'))
      if(job)return reject(Error('Already reading'))
      const env={...process.env,PATH:'/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin',PYTHONUNBUFFERED:'1',HF_HUB_DISABLE_TELEMETRY:'1',HF_HUB_DISABLE_IMPLICIT_TOKEN:'1',TOKENIZERS_PARALLELISM:'false',DO_NOT_TRACK:'1'}
      delete env.PYTHONPATH;delete env.PYTHONHOME
      const child=spawn(python,['-B',join(engine,'render.py')],{cwd:local,env:{...env,EDKEST_HOME:local},detached:true})
      job=child
      const blocker=powerSaveBlocker.start('prevent-app-suspension')
      let error='',log='',result
      child.on('error',e=>{error=e.message})
      child.stderr.on('data',d=>{
        log=(log+d).slice(-1800)
        if(String(d).includes('Preparing the local model'))win?.webContents.send('progress',{message:'Preparing Qwen3-TTS · first download about 2.5 GB'})
      })
      createInterface({input:child.stdout}).on('line',line=>{
        try{
          const data=JSON.parse(line)
          if(data.error)error=data.error
          else if(data.result)result=data.result
          else win?.webContents.send('progress',data)
        }catch{}
      })
      child.on('close',code=>{
        powerSaveBlocker.stop(blocker)
        job=null
        if(child.stopping)return resolve(null)
        if(code===0&&result){
          if(spec.mode==='passage')shell.showItemInFolder(spec.destination)
          return resolve(result)
        }
        reject(Error(error||log||'The audio engine stopped. Run Install.command again to check the runtime.'))
      })
      child.stdin.on('error',()=>{})
      child.stdin.end(JSON.stringify({...spec,id:String(Date.now())}))
    })
  })
}
function launch(){
  if(!fs.existsSync(join(engine,'render.py'))){
    dialog.showErrorBox('Missing Narrator files','Reinstall EdKest Studio or run Install.command in the source folder.');app.quit();return
  }
  for(const p of [local,voices,out,singClips,singBacking,singTakes])fs.mkdirSync(p,{recursive:true,mode:0o700})
  win=new BrowserWindow({width:1250,height:840,minWidth:960,minHeight:685,title:'EdKest Studio',
    backgroundColor:'#f6f5f0',titleBarStyle:'hiddenInset',trafficLightPosition:{x:19,y:23},
    webPreferences:{preload:join(__dirname,'preload.cjs'),spellcheck:false,sandbox:true,contextIsolation:true,nodeIntegration:false}})
  win.webContents.setWindowOpenHandler(()=>({action:'deny'}))
  win.webContents.on('will-navigate',e=>e.preventDefault())
  win.webContents.session.setPermissionRequestHandler((wc,p,cb,d)=>cb(wc===win.webContents&&p==='media'&&d.mediaTypes?.length===1&&d.mediaTypes[0]==='audio'))
  win.webContents.session.setPermissionCheckHandler((wc,p)=>wc===win.webContents&&p==='media')
  win.on('close',e=>{
    const reading=job&&!job.stopping
    const singing=singJob&&!singJob.stopping
    if(reading||singing){
      const msg=singing&&!reading?'Stop rendering and quit?':'Stop this reading and quit?'
      const detail=singing&&!reading?'Incomplete singing output is cleaned up, and your edits are saved.':'Completed passages are saved for the next run.'
      const keep=singing&&!reading?'Keep rendering':'Keep reading'
      const choice=dialog.showMessageBoxSync(win,{message:msg,detail,buttons:[keep,'Stop and quit']})
      if(!choice)return e.preventDefault()
      if(reading)cancel()
      if(singing)cancelSinging()
    }
  })
  win.on('closed',()=>{win=null;app.quit()})
  win.loadFile(join(__dirname,'index.html'))
}
if(!app.requestSingleInstanceLock())app.quit()
else{
  app.on('second-instance',()=>win?.focus())
  app.whenReady().then(()=>{connect();launch()})
}
