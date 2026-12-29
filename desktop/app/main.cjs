const {app,BrowserWindow,ipcMain,dialog,shell,systemPreferences,powerSaveBlocker}=require('electron')
const fs=require('node:fs'),path=require('node:path'),{spawn}=require('node:child_process')
const {randomUUID}=require('node:crypto'),{createInterface}=require('node:readline')
const {join}=path
const local=join(app.getPath('appData'),'EdKest Narrator')
const engine=app.isPackaged?process.resourcesPath:join(__dirname,'..','..','engine')
const voices=join(local,'Voices'),out=join(local,'Takes')
const python=join(local,'Runtime','bin','python')
const state=join(local,'Projects.json')
const read=f=>fs.readFileSync(f,'utf8').trim()
let win,job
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
function invoke(name,fn){
  ipcMain.handle(name,(e,...args)=>{
    if(!win||e.sender!==win.webContents||e.senderFrame!==win.webContents.mainFrame) throw Error('Wrong window')
    return fn(...args)
  })
}
function cancel(){
  if(job && job.exitCode===null){job.stopping=true;try{process.kill(-job.pid,'SIGTERM')}catch{}}
}
function connect(){
  invoke('init',()=>{
    if(fs.existsSync(state))return JSON.parse(read(state))
    const scripts={
      en:['I meant to take a five-minute walk. Then I saw a very interesting door.'],
      ru:['Я собирался прогуляться минут пять. А потом увидел одну очень интересную дверь.']
    }
    return {voices:[],projects:[{title:'First reading',scripts,lang:'en',
      voice:null,index:0,pace:1,pause:.45,take:1}],current:0}
  })
  invoke('save',s=>{
    const data=JSON.stringify(s)
    if(!Array.isArray(s.projects)||!s.projects.length||!Array.isArray(s.voices)) throw Error('Invalid project')
    fs.writeFileSync(state+'.tmp',data,{mode:0o600})
    fs.renameSync(state+'.tmp',state)
  })
  invoke('permission',()=>systemPreferences.askForMediaAccess('microphone'))
  invoke('record',bytes=>{
    const buf=Buffer.from(bytes)
    if(buf.length>1500000||buf.toString('ascii',0,4)!=='RIFF'||buf.toString('ascii',8,12)!=='WAVE')throw Error('Use a voice sample of 3–30 seconds.')
    const id=randomUUID()
    fs.writeFileSync(join(voices,id+'.wav'),buf,{flag:'wx',mode:0o600})
    return id
  })
  invoke('voice',id=>{
    if(!/^[a-z0-9-]{1,60}$/.test(id))throw Error('Invalid voice ID')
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
  invoke('stop',cancel)
  invoke('start',spec=>new Promise((resolve,reject)=>{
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
      if(code===0&&result)return resolve(result)
      reject(Error(error||log||'The audio engine stopped. Run Install.command again to check the runtime.'))
    })
    child.stdin.on('error',()=>{})
    child.stdin.end(JSON.stringify({...spec,id:String(Date.now())}))
  }))
}
function launch(){
  if(!fs.existsSync(join(engine,'render.py'))||!fs.existsSync(python)){
    dialog.showErrorBox('Missing Narrator files','Run Install.command in the source folder on this Mac to set up the Python runtime.');app.quit();return
  }
  for(const p of [local,voices,out])fs.mkdirSync(p,{recursive:true,mode:0o700})
  win=new BrowserWindow({width:1250,height:840,minWidth:960,minHeight:685,title:'EdKest Studio',
    backgroundColor:'#f6f5f0',titleBarStyle:'hiddenInset',trafficLightPosition:{x:19,y:23},
    webPreferences:{preload:join(__dirname,'preload.cjs'),spellcheck:false,sandbox:true,contextIsolation:true,nodeIntegration:false}})
  win.webContents.setWindowOpenHandler(()=>({action:'deny'}))
  win.webContents.on('will-navigate',e=>e.preventDefault())
  win.webContents.session.setPermissionRequestHandler((wc,p,cb,d)=>cb(wc===win.webContents&&p==='media'&&d.mediaTypes?.length===1&&d.mediaTypes[0]==='audio'))
  win.webContents.session.setPermissionCheckHandler((wc,p)=>wc===win.webContents&&p==='media')
  win.on('close',e=>{
    if(job&&!job.stopping){
      const choice=dialog.showMessageBoxSync(win,{message:'Stop this reading and quit?',detail:'Completed passages are saved for the next run.',buttons:['Keep reading','Stop and quit']})
      if(!choice)return e.preventDefault()
      cancel()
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
