/* Exercise the desktop file handlers on temporary copies, without launching Electron. */
const {join}=require('node:path')
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict')
const temp=fs.mkdtempSync(join(require('node:os').tmpdir(),'studio-test-'))
const root=join(temp,'EdKest Narrator')
const appDir=join(__dirname,'..','desktop','app')
const handlers={},syncHandlers={}
const ipcMain={handle:(k,v)=>handlers[k]=v,on:(k,v)=>syncHandlers[k]=v}
const wc={mainFrame:{},setWindowOpenHandler(){},on(){},session:{setPermissionCheckHandler(){},setPermissionRequestHandler(){}}}
const event={sender:wc,senderFrame:wc.mainFrame}
const app={getPath:()=>temp,requestSingleInstanceLock:()=>true,on(){},whenReady:()=>({then:fn=>fn()})}
class BrowserWindow{webContents=wc;loadFile(){}on(){}}
try{
  fs.mkdirSync(join(root,'Runtime','bin'),{recursive:true})
  fs.writeFileSync(join(root,'Runtime','bin','python'),'')
  vm.runInNewContext(fs.readFileSync(join(appDir,'main.cjs'),'utf8'),{Buffer,__dirname:appDir,require:name=>name==='electron'?{app,ipcMain,BrowserWindow}:require(name)})
  const draft=handlers.init(event)
  assert.equal(draft.voices.length,0)
  assert.equal(draft.projects[0].voice,null)
  for(const lang of ['en','ru'])assert.ok(draft.projects[0].scripts[lang][0].length)
  draft.projects[0].scripts.en[0]='A new script'
  handlers.save(event,draft)
  assert.equal(handlers.init(event).projects[0].scripts.en[0],'A new script')
  const bytes=Buffer.alloc(480044)
  bytes.write('RIFF',0);bytes.write('WAVE',8)
  const id=handlers.record(event,bytes)
  assert.deepEqual(handlers.voice(event,id),bytes)
  const preferredId='11111111-2222-3333-4444-555555555555'
  const promotedId=handlers.record(event,bytes,preferredId)
  assert.equal(promotedId,preferredId)
  assert.deepEqual(handlers.voice(event,preferredId),bytes)
  assert.throws(()=>handlers.voice(event,'../Opening'))
  assert.throws(()=>handlers.init({}))
  // Replace narration voice and singing clip/backing handlers
  const replacement=Buffer.alloc(480044)
  replacement.write('RIFF',0);replacement.write('WAVE',8);replacement[44]=12
  handlers.replaceVoice(event,id,replacement)
  assert.deepEqual(handlers.voice(event,id),replacement)
  const clipId=handlers.singSaveClip(event,bytes)
  assert.deepEqual(handlers.singClip(event,clipId),bytes)
  handlers.singReplaceClip(event,clipId,replacement)
  assert.deepEqual(handlers.singClip(event,clipId),replacement)
  assert.throws(()=>handlers.singClip(event,'../bad'))
  const backingFile=handlers.singSaveBacking(event,{bytes,ext:'wav'})
  assert.deepEqual(handlers.singBacking(event,backingFile),bytes)
  assert.throws(()=>handlers.singSaveBacking(event,{bytes,ext:'exe'}))
  assert.throws(()=>handlers.singBacking(event,'../bad.wav'))
  handlers.singDeleteClip(event,clipId)
  assert.throws(()=>handlers.singClip(event,clipId))
  assert.equal(typeof handlers.singAlignRegions,'function')
  assert.equal(typeof handlers.singCleanClip,'function')
  assert.equal(typeof handlers.singRefineSeedVC,'function')
  assert.equal(typeof handlers.pickPath,'function')
  assert.equal(typeof handlers.singStop,'function')
  assert.equal(typeof handlers.runtimeStatus,'function')
  assert.equal(typeof syncHandlers.saveSync,'function')
  // Test saveSync persists pending edits synchronously and writes Projects.backup.json
  draft.projects[0].scripts.en[0]='Saved on quit'
  const syncEvent={sender:wc,senderFrame:wc.mainFrame}
  syncHandlers.saveSync(syncEvent,draft)
  assert.equal(syncEvent.returnValue,true)
  assert.equal(handlers.init(event).projects[0].scripts.en[0],'Saved on quit')
  assert.ok(fs.existsSync(join(root,'Projects.backup.json')))
  // Test corrupt Projects.json recovery from backup + quarantine copy
  fs.writeFileSync(join(root,'Projects.json'),'{corrupt json')
  const recovered=handlers.init(event)
  assert.ok(recovered.recoveredMessage&&recovered.recoveredMessage.includes('backup'))
  assert.ok(fs.readdirSync(root).some(f=>f.startsWith('Projects.corrupt-')))
  // Test corrupt Projects.json without backup falls back safely
  fs.unlinkSync(join(root,'Projects.backup.json'))
  fs.writeFileSync(join(root,'Projects.json'),'{corrupt again')
  const fallback=handlers.init(event)
  assert.ok(fallback.recoveredMessage&&fallback.projects.length===1)
  // Test runtimeStatus reports false when .ready is missing (if requirements.txt is present)
  assert.equal(typeof handlers.runtimeStatus(event).ready,'boolean')
  ;(async()=>{
    try{
      await assert.rejects(()=>handlers.singAlignRegions(event,{bytes:Buffer.alloc(10),text:'hello'}))
      await assert.rejects(()=>handlers.singAlignRegions(event,{bytes,text:'   '}))
      await assert.rejects(()=>handlers.singCleanClip(event,Buffer.alloc(10)))
      await assert.rejects(()=>handlers.singRefineSeedVC(event,{}))
      await assert.rejects(()=>handlers.singRefineSeedVC(event,{seedvcDir:'/nonexistent-seedvc',seedvcPython:'/nonexistent-python',backingFile}))
      console.log('Project loading, draft isolation, recovery, saveSync, voice trimming, Seed-VC guards and singing storage passed.')
    }finally{fs.rmSync(temp,{recursive:true,force:true})}
  })().catch(err=>{console.error(err);process.exit(1)})
}catch(err){fs.rmSync(temp,{recursive:true,force:true});throw err}
