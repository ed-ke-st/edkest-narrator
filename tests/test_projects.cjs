/* Exercise the desktop file handlers on temporary copies, without launching Electron. */
const {join}=require('node:path')
const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict')
const temp=fs.mkdtempSync(join(require('node:os').tmpdir(),'studio-test-'))
const root=join(temp,'EdKest Narrator')
const appDir=join(__dirname,'..','desktop','app')
const handlers={}
const ipcMain={handle:(k,v)=>handlers[k]=v}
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
  assert.throws(()=>handlers.voice(event,'../Opening'))
  assert.throws(()=>handlers.init({}))
  console.log('Project loading, draft isolation and reference storage passed.')
}finally{fs.rmSync(temp,{recursive:true,force:true})}
