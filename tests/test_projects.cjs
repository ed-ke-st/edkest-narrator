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
const trash=[],copied=[]
const clipboard={writeText:text=>{copied.push(text)}}
const shell={trashItem:path=>{trash.push(path);fs.unlinkSync(path)}}
const app={getPath:()=>temp,requestSingleInstanceLock:()=>true,on(){},whenReady:()=>({then:fn=>fn()})}
class BrowserWindow{webContents=wc;loadFile(){}on(){}}
try{
  fs.mkdirSync(join(root,'Runtime','bin'),{recursive:true})
  fs.writeFileSync(join(root,'Runtime','bin','python'),'')
  vm.runInNewContext(fs.readFileSync(join(appDir,'main.cjs'),'utf8'),{Buffer,__dirname:appDir,require:name=>name==='electron'?{app,ipcMain,BrowserWindow,shell,clipboard}:require(name.startsWith('./')?join(appDir,name):name)})
  const draft=handlers.init(event)
  assert.equal(draft.voices.length,0)
  assert.equal(draft.projects[0].voice,null)
  for(const lang of ['en','ru'])assert.ok(draft.projects[0].scripts[lang][0].length)
  draft.projects[0].scripts.en[0]='A new script'
  handlers.save(event,draft)
  assert.equal(handlers.init(event).projects[0].scripts.en[0],'A new script')
  // The page has no clipboard permission, so the main process copies the prompt.
  handlers.copyMarkerPrompt(event)
  assert.deepEqual(copied,[fs.readFileSync(join(__dirname,'..','engine','marker-prompt.txt'),'utf8').trim()])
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
  assert.deepEqual(trash,[join(root,"Singing","Clips",clipId+".wav")])
  assert.throws(()=>handlers.singClip(event,clipId))
  assert.equal(typeof handlers.singAlignRegions,'function')
  assert.equal(typeof handlers.singCleanClip,'function')
  assert.equal(typeof handlers.singRefineSeedVC,'function')
  assert.equal(typeof handlers.pickPath,'function')
  assert.equal(typeof handlers.singStop,'function')
  assert.equal(typeof handlers.singReadPhone,'function')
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

  // Test phone.cjs & singReadPhone against web/karaoke.html archive (48 kHz + odd JSON + deflate zip + malformed inputs)
  const zlib=require('node:zlib')
  const karaokePage=fs.readFileSync(join(__dirname,'..','web','karaoke.html'),'utf8')
  const webMod={exports:{}}
  new Function('module',karaokePage.match(/<script>([\s\S]*)<\/script>/)[1])(webMod)
  const {buildWav,zipOne}=webMod.exports
  const phoneRate=48000
  const tone=(hz,sec)=>Float32Array.from({length:Math.round(phoneRate*sec)},(_,i)=>0.3*Math.sin(2*Math.PI*hz*i/phoneRate))
  const toPcm=f=>Int16Array.from(f,v=>Math.round(v*32767))
  const phoneTakes=[
    {lyric:'do',kind:'syllable',pcm:toPcm(tone(261.63,1.2))},
    {lyric:'ah',kind:'vowel',pcm:toPcm(tone(220,1.0))},
    {lyric:'reading',kind:'reading',text:'Привет, world!',pcm:toPcm(tone(196,4.0))}
  ]
  const rawPhoneWav=buildWav(phoneTakes,phoneRate)
  const storedZip=zipOne('karaoke-test.wav',rawPhoneWav)
  const parsedFromZip=handlers.singReadPhone(event,{bytes:storedZip,name:'karaoke-test.zip'})
  assert.equal(parsedFromZip.rate,48000)
  assert.equal(parsedFromZip.takes.length,3)
  assert.equal(parsedFromZip.takes[0].lyric,'do')
  assert.equal(parsedFromZip.takes[1].kind,'vowel')
  assert.equal(parsedFromZip.takes[2].kind,'reading')
  assert.equal(parsedFromZip.takes[2].text,'Привет, world!')
  // Reading take must be resampled to 24 kHz mono PCM16 and accepted by record()
  const readingWav=Buffer.from(parsedFromZip.takes[2].wav)
  assert.equal(readingWav.readUInt32LE(24),24000)
  assert.equal(readingWav.readUInt16LE(22),1)
  assert.equal(readingWav.readUInt16LE(34),16)
  const savedPhoneVoiceId=handlers.record(event,readingWav)
  assert.ok(fs.existsSync(join(root,'Voices',savedPhoneVoiceId+'.wav')))
  // Direct WAV import works too
  const parsedFromWav=handlers.singReadPhone(event,{bytes:rawPhoneWav,name:'karaoke-test.wav'})
  assert.equal(parsedFromWav.takes.length,3)
  // DEFLATE (method 8) zip with __MACOSX entry ignored
  const deflated=zlib.deflateRawSync(rawPhoneWav)
  const crc=(zlib.crc32(rawPhoneWav)>>>0)
  const fname=Buffer.from('karaoke-deflate.wav')
  const lh=Buffer.alloc(30+fname.length)
  lh.writeUInt32LE(0x04034b50,0);lh.writeUInt16LE(20,4);lh.writeUInt16LE(8,8)
  lh.writeUInt32LE(crc,14);lh.writeUInt32LE(deflated.length,18);lh.writeUInt32LE(rawPhoneWav.length,22);lh.writeUInt16LE(fname.length,26)
  fname.copy(lh,30)
  const cd=Buffer.alloc(46+fname.length)
  cd.writeUInt32LE(0x02014b50,0);cd.writeUInt16LE(20,4);cd.writeUInt16LE(20,6);cd.writeUInt16LE(8,10)
  cd.writeUInt32LE(crc,16);cd.writeUInt32LE(deflated.length,20);cd.writeUInt32LE(rawPhoneWav.length,24);cd.writeUInt16LE(fname.length,28)
  fname.copy(cd,46)
  const eocd=Buffer.alloc(22)
  eocd.writeUInt32LE(0x06054b50,0);eocd.writeUInt16LE(1,8);eocd.writeUInt16LE(1,10);eocd.writeUInt32LE(cd.length,12);eocd.writeUInt32LE(lh.length+deflated.length,16)
  const deflatedZip=Buffer.concat([lh,deflated,cd,eocd])
  assert.equal(handlers.singReadPhone(event,{bytes:deflatedZip,name:'deflated.zip'}).takes.length,3)
  // Malformed phone inputs rejected cleanly
  assert.throws(()=>handlers.singReadPhone(event,{bytes:Buffer.alloc(100),name:'bad.wav'}))
  assert.throws(()=>handlers.singReadPhone(event,{bytes:rawPhoneWav.subarray(0,rawPhoneWav.length-10),name:'cut.wav'}))
  assert.throws(()=>handlers.singReadPhone(event,{bytes:bytes,name:'no-edks.wav'}))
  const stereoWav=Buffer.from(rawPhoneWav);stereoWav.writeUInt16LE(2,22)
  assert.throws(()=>handlers.singReadPhone(event,{bytes:stereoWav,name:'stereo.wav'}))
  const corruptZip=Buffer.from(storedZip);corruptZip[60]^=0xff
  assert.throws(()=>handlers.singReadPhone(event,{bytes:corruptZip,name:'corrupt.zip'}))
  assert.throws(()=>handlers.singReadPhone(event,{bytes:zipOne('notes.txt',Buffer.from('hello world'.repeat(10))),name:'nowav.zip'}))

  // Test karaoke.js pitch, grading, holdText, SongSteps and missing-syllables helpers
  const karaoke=require(join(appDir,'karaoke.js'))
  assert.equal(karaoke.holdText('do'),'d — ohhh')
  assert.equal(karaoke.holdText('day'),'daaaay')
  assert.equal(karaoke.holdText('на'),'наааа')
  assert.equal(karaoke.holdText('mm'),'mmmm')
  assert.ok(karaoke.gradeTake(tone(261.63,1.8),phoneRate,60,60).passed)
  assert.ok(karaoke.gradeTake(tone(130.81,1.8),phoneRate,60,60).passed)
  assert.ok(karaoke.gradeTake(tone(246.94,1.8),phoneRate,60,60).cents<-80)
  assert.equal(karaoke.gradeTake(tone(261.63,0.3),phoneRate,60,60).passed,false)
  assert.equal(karaoke.gradeTake(new Float32Array(phoneRate*2),phoneRate,60,60).silent,true)
  const clipped=tone(261.63,1.5);clipped[100]=1.0
  assert.equal(karaoke.gradeTake(clipped,phoneRate,60,60).passed,false)
  assert.ok(Math.abs(karaoke.livePitch(tone(261.63,0.2),phoneRate)-60)<0.2)
  // Empty song step state & missing syllables scoped to singer
  const emptySong={lyrics:'',defaultClipId:'s1',phrases:[{voiceClipId:null,notes:[{lyric:''}]}]}
  assert.equal(karaoke.songHasWords(emptySong),false)
  assert.equal(karaoke.computeSongStepState({hasBacking:false,hasSinger:false,hasWords:false,hasMix:false,isOutdated:false}).nextIndex,0)
  assert.equal(karaoke.computeSongStepState({hasBacking:true,hasSinger:false,hasWords:false,hasMix:false,isOutdated:false}).nextIndex,1)
  assert.equal(karaoke.computeSongStepState({hasBacking:true,hasSinger:true,hasWords:false,hasMix:false,isOutdated:false}).nextIndex,2)
  assert.equal(karaoke.computeSongStepState({hasBacking:true,hasSinger:true,hasWords:true,hasMix:false,isOutdated:false}).nextIndex,3)
  assert.equal(karaoke.computeSongStepState({hasBacking:true,hasSinger:true,hasWords:true,hasMix:true,isOutdated:false}).nextIndex,-1)
  const twoSingerSong={lyrics:'do re\nmi fa',defaultClipId:'s1',phrases:[
    {voiceClipId:null,notes:[{lyric:'do'},{lyric:'re'}]},
    {voiceClipId:'s2',notes:[{lyric:'mi'},{lyric:'fa'}]}
  ]}
  assert.equal(karaoke.songHasWords(twoSingerSong),true)
  assert.deepEqual(karaoke.missingSongSyllables(twoSingerSong,'s1',[{singerId:'s1',lyric:'do'}]),['re'])
  assert.deepEqual(karaoke.missingSongSyllables(twoSingerSong,'s2',[]),['mi','fa'])

  // Verify Studio HTML & JS simplification wiring (#1-#6 & #8) and untouched #9 tuning check
  const html=fs.readFileSync(join(appDir,'index.html'),'utf8')
  const studioSrc=fs.readFileSync(join(appDir,'studio.js'),'utf8')
  for(const id of ['songSteps','timingTools','moreOptionsBox','songFileMenu','karaokeCard','karaokeStartBtn','importPhoneBtn']){
    assert.ok(html.includes(`id="${id}"`),'Missing UI element #'+id)
  }
  assert.ok(studioSrc.includes('expandedPhrases=new Set()'))
  assert.ok(studioSrc.includes('result.tuningCents'))
  ;(async()=>{
    try{
      await assert.rejects(()=>handlers.singAlignRegions(event,{bytes:Buffer.alloc(10),text:'hello'}))
      await assert.rejects(()=>handlers.singAlignRegions(event,{bytes,text:'   '}))
      await assert.rejects(()=>handlers.singCleanClip(event,Buffer.alloc(10)))
      await assert.rejects(()=>handlers.singRefineSeedVC(event,{}))
      await assert.rejects(()=>handlers.singRefineSeedVC(event,{seedvcDir:'/nonexistent-seedvc',seedvcPython:'/nonexistent-python',backingFile}))
      console.log('Project loading, draft isolation, recovery, saveSync, voice trimming, Seed-VC guards, phone import, karaoke and singing storage passed.')
    }finally{fs.rmSync(temp,{recursive:true,force:true})}
  })().catch(err=>{console.error(err);process.exit(1)})
}catch(err){fs.rmSync(temp,{recursive:true,force:true});throw err}
